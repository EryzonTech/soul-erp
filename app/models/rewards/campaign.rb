module Rewards
  class Campaign < ApplicationRecord
    self.table_name = "reward_campaigns"

    has_many :versions, class_name: "Rewards::CampaignVersion", inverse_of: :campaign
    has_one :budget_plan, class_name: "Rewards::BudgetPlan", inverse_of: :campaign

    validates :name, presence: true, length: { maximum: 120 }
    validates :status, inclusion: { in: %w[draft active inactive] }

    scope :active, -> { where(status: "active") }

    def current_version
      versions.order(created_at: :desc, id: :desc).first
    end

    def has_issued_cards?
      Card.where(campaign_id: id).exists? ||
        (budget_plan.present? && budget_plan.entries.where.not(first_card_id: nil).exists?)
    end

    def budget_locked?
      budget_plan.present? && has_issued_cards?
    end

    def in_use?
      version_ids = versions.pluck(:id)
      BudgetPlan.where(campaign_id: id).exists? ||
        Card.where(campaign_id: id).exists? ||
        (version_ids.any? && Match.where(campaign_version_id: version_ids).exists?)
    end

    def delete_if_unused!(actor:)
      Setting.with_configuration_lock do
        lock!
        if in_use?
          errors.add(:base, "Cannot delete this campaign because it has a reserved budget plan or issued cards. Pause it instead.")
          return false
        end

        Audit.record!(actor: actor, subject: self, action: "delete", details: { name: name })
        CampaignVersion.where(campaign_id: id).delete_all
        destroy!
        true
      end
    end

    def save_version!(attributes, actor:, expected_version_id: nil)
      Setting.with_configuration_lock(requires_new: true) do
        if persisted?
          lock!
          current_id = current_version&.id
          raise StaleRevision.new(current_id) unless current_id && current_id.to_s == expected_version_id.to_s
        end
        previous_status = status
        version = CampaignVersion.new(attributes)
        validate_budget_revision!(version)
        replace_unissued_plan = budget_plan.present? && !budget_locked? &&
          (version.status != "active" || budget_attributes_changed?(budget_plan.campaign_version, version))
        update!(name: version.name, status: version.status)
        version.campaign = self
        version.save!
        # The admin overlap check can abort this revision while the configuration lock is held.
        yield version if block_given? && version.status == "active"
        if replace_unissued_plan
          BudgetEntry.where(budget_plan_id: budget_plan.id).delete_all
          budget_plan.destroy!
          association(:budget_plan).reset
        end
        reserve_budget!(version) if version.status == "active" && version.budgeted? && !budget_plan
        action = previous_status.nil? ? "create" : (status == previous_status ? "edit" : status)
        details = { version_id: version.id }
        details[:budget_re_reserved] = true if replace_unissued_plan && budget_plan.present?
        Audit.record!(actor: actor, subject: self, action: action, details: details)
        version
      end
    end

    private

    def budget_attributes_changed?(original, version)
      CampaignVersion::FROZEN_BUDGET_ATTRIBUTES.any? do |field|
        next false if field == "budget_rupees" && original.daily_schedule?

        previous, current = [ original[field], version[field] ]
        if field == "budget_allocations"
          normalize_allocations(previous) != normalize_allocations(current)
        elsif previous.is_a?(Array)
          previous.sort != current.sort
        else
          previous != current
        end
      end
    end

    def validate_budget_revision!(version)
      if budget_locked?
        return unless budget_attributes_changed?(budget_plan.campaign_version, version)

        version.errors.add(:base, "The roster, earning dates, budget, schedule, and reward model are locked because cards have already been issued. Duplicate this campaign to create a new allocation.")
      elsif persisted? && has_issued_cards? && version.budgeted? && versions.exists?(status: "active")
        version.errors.add(:model_version, "cannot switch an existing active campaign with issued cards to a cash budget. Duplicate it to create a new allocation.")
      else
        return
      end
      raise ActiveRecord::RecordInvalid, version
    end

    def normalize_allocations(allocations)
      return {} unless allocations.is_a?(Hash)

      allocations.each_with_object({}) do |(key, value), out|
        next if value.blank?

        str_key = key.to_s
        if str_key == "split_by" && value.is_a?(Array)
          out[str_key] = value.map(&:to_s).uniq.sort
        elsif str_key == "daily" && value.is_a?(Hash)
          normalized_days = value.each_with_object({}) do |(day, day_hash), days_out|
            next unless day_hash.is_a?(Hash)

            clean_day = normalize_allocations(day_hash)
            days_out[day.to_s] = clean_day if clean_day.any?
          end
          out[str_key] = normalized_days if normalized_days.any?
        elsif value.is_a?(Hash)
          clean = value.reject { |_, v| v.blank? }.transform_keys(&:to_s)
          out[str_key] = clean if clean.any?
        else
          out[str_key] = value
        end
      end
    end

    def reserve_budget!(version)
      roster = AssignmentRoster.new(version)
      distribution = if version.daily_schedule?
        DailyBudgetDistribution.new(version, roster: roster, reserve: true)
      else
        ScopedBudgetDistribution.new(version, roster: roster, reserve: true)
      end
      unless distribution.valid?
        distribution.errors.each { |attribute, message| version.errors.add(attribute, message) }
        raise ActiveRecord::RecordInvalid, version
      end

      plan = BudgetPlan.reserve!(version, distribution)
      association(:budget_plan).target = plan
    end
  end
end
