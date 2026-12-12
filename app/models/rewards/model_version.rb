module Rewards
  class ModelVersion < ApplicationRecord
    self.table_name = "reward_model_versions"

    belongs_to :model, class_name: "Rewards::Model", inverse_of: :versions

    validates :name, presence: true, length: { maximum: 120 }
    validates :status, inclusion: { in: %w[draft active inactive] }
    validates :description, length: { maximum: 4_000 }
    validates :winning_share, inclusion: { in: 1..BASIS_POINTS, message: "must be greater than 0% and at most 100%" }, if: :budgeted?
    validates :coin_share, inclusion: { in: 0..BASIS_POINTS, message: "must be from 0% to 100%" }, if: :budgeted?
    validates :coin_amount, inclusion: { in: 1..MAX_REWARD, message: "must be a positive whole number of coins within the reward limit" },
      if: -> { budgeted? && (coin_share.to_i.positive? || coin_amount.present?) }
    validate :validate_distribution

    def budgeted?
      model&.budgeted?
    end

    def draw
      ticket = SecureRandom.random_number(BASIS_POINTS)
      outcome = outcomes.find { |row| (ticket -= row.fetch("weight")) < 0 }
      lower, upper = outcome.values_at("minimum", "maximum")
      { outcome_type: outcome.fetch("kind"), category: outcome["category"], amount: lower + SecureRandom.random_number(upper - lower + 1) }
    end

    def readonly?
      persisted?
    end

    private

    def validate_distribution
      if !outcomes.is_a?(Array) || outcomes.empty? || outcomes.size > 100
        errors.add(:outcomes, "must contain between 1 and 100 rows")
        return
      end
      return validate_budget_tiers if budgeted?

      total = 0
      outcomes.each_with_index do |row, index|
        kind, weight, minimum, maximum, category = row.values_at("kind", "weight", "minimum", "maximum", "category")
        if weight.is_a?(Integer) && weight.between?(1, BASIS_POINTS)
          total += weight
        else
          errors.add(:outcomes, "row #{index + 1} requires a probability greater than zero")
        end
        errors.add(:outcomes, "row #{index + 1} category is too long") if category.to_s.length > 120
        next if kind.blank? && status == "draft" && minimum.nil? && maximum.nil?

        valid_value = if kind == "better_luck"
          minimum == 0 && maximum == 0
        elsif CURRENCIES.include?(kind)
          minimum.is_a?(Integer) && maximum.is_a?(Integer) && minimum.between?(1, MAX_REWARD) && maximum.between?(minimum, MAX_REWARD)
        end
        errors.add(:outcomes, "row #{index + 1} has an invalid type or amount") unless valid_value
      end
      errors.add(:outcomes, "must total exactly 100%") unless total == BASIS_POINTS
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
    end
  end
end
