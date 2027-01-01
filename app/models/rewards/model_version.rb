module Rewards
  class ModelVersion < ApplicationRecord
    self.table_name = "reward_model_versions"

    belongs_to :model, class_name: "Rewards::Model", inverse_of: :versions
    attr_accessor :better_luck_share

    validates :name, presence: true, length: { maximum: 120 }
    validates :status, inclusion: { in: %w[draft active inactive] }
    validates :description, length: { maximum: 4_000 }
    validates :winning_share, inclusion: { in: 1..BASIS_POINTS, message: "must be greater than 0% and at most 100%" }
    validates :coin_share, inclusion: { in: 0..BASIS_POINTS, message: "must be from 0% to 100%" }
    validates :coin_amount, inclusion: { in: 1..MAX_REWARD, message: "must be a positive whole number of coins within the reward limit" },
      if: -> { coin_share.to_i.positive? || coin_amount.present? }
    validate :validate_participant_shares
    validate :validate_distribution
    validate :validate_budget

    # Preserve historical versions for issued cards, but do not offer an older
    # cap (or an uncapped preset) for a new allocation after a budget is published.
    scope :available_for_allocation, -> {
      where(<<~SQL.squish)
        NOT EXISTS (
          SELECT 1 FROM reward_model_versions newer
          WHERE newer.model_id = reward_model_versions.model_id
            AND newer.id > reward_model_versions.id
            AND newer.status = 'active' AND newer.budget_rupees IS NOT NULL
        )
      SQL
    }

    # Show older versions in the same units as new models, keeping their saved
    # percentages intact for campaigns that reference those versions.
    def participant_coin_share
      return coin_share if coin_share_of_total?

      ((BASIS_POINTS - winning_share.to_i) * coin_share.to_i).fdiv(BASIS_POINTS).round
    end

    def participant_better_luck_share
      return better_luck_share unless better_luck_share.nil?

      [ BASIS_POINTS - winning_share.to_i - participant_coin_share.to_i, 0 ].max
    end

    def coin_recipient_count(population, cash_pool)
      available = population - cash_pool
      return available * coin_share / BASIS_POINTS unless coin_share_of_total?
      return available if winning_share + coin_share == BASIS_POINTS

      population * coin_share / BASIS_POINTS
    end

    def readonly?
      persisted?
    end

    private

    def validate_participant_shares
      return unless coin_share_of_total? && winning_share&.between?(1, BASIS_POINTS) && coin_share.present?

      unless better_luck_share.nil?
        unless better_luck_share.is_a?(Integer) && better_luck_share.between?(0, BASIS_POINTS)
          errors.add(:better_luck_share, "must be from 0% to 100%")
          return
        end

        total = winning_share + coin_share + better_luck_share
        return if total == BASIS_POINTS

        errors.add(:better_luck_share, "with cash pool and coin winners must total exactly 100% (currently #{total.fdiv(100).to_s.delete_suffix(".0")}%)")
        return
      end

      return if winning_share + coin_share <= BASIS_POINTS

      maximum = (BASIS_POINTS - winning_share).fdiv(100)
      errors.add(:coin_share, "cannot exceed #{maximum.to_s.delete_suffix(".0")}% of all participants")
    end

    def validate_budget
      raw = budget_rupees_before_type_cast
      return if raw.blank?

      unless raw.to_s.match?(/\A\d{1,19}\z/) && budget_rupees.between?(1, CampaignVersion::MAX_BUDGET_RUPEES)
        errors.add(:budget_rupees, "must be a positive whole-rupee amount")
      end
    end

    def validate_distribution
      if !outcomes.is_a?(Array) || outcomes.empty? || outcomes.size > 100
        errors.add(:outcomes, "must contain between 1 and 100 rows")
        return
      end
      validate_budget_tiers
    end

    def validate_budget_tiers
      outcomes.each_with_index do |row, index|
        unless row["category"].present? && row["category"].length <= 120
          errors.add(:outcomes, "tier #{index + 1} needs a name of up to 120 characters")
        end
        %w[winner_share budget_share].each do |key|
          value = row[key]
          unless value.is_a?(Integer) && value.between?(1, BASIS_POINTS)
            errors.add(:outcomes, "tier #{index + 1} #{key.humanize.downcase} must be greater than 0% and at most 100%")
          end
        end
      end
      unless outcomes.sum { |row| row["budget_share"].to_i } == BASIS_POINTS
        errors.add(:outcomes, "tier budget shares must total exactly 100%")
      end
      if winning_share&.between?(1, BASIS_POINTS) && outcomes.sum { |row| row["winner_share"].to_i } != winning_share
        errors.add(:outcomes, "tier winner shares must total the cash pool (#{winning_share.fdiv(100).to_s.delete_suffix(".0")}%)")
      end
    end
  end
end
