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
      Setting.with_configuration_lock(requires_new: block_given?) do
        if persisted?
          lock!
          current_id = current_version&.id
          raise StaleRevision.new(current_id) unless current_id && current_id.to_s == expected_version_id.to_s
        end
        previous_status = status
        version = CampaignVersion.new(attributes)
        validate_budget_revision!(version)
        update!(name: version.name, status: version.status)
        version.campaign = self
        version.save!
        # The admin overlap check can abort this revision while the configuration lock is held.
        yield version if block_given? && version.status == "active"
        reserve_budget!(version) if version.status == "active" && version.budgeted? && !budget_plan
        action = previous_status.nil? ? "create" : (status == previous_status ? "edit" : status)
        Audit.record!(actor: actor, subject: self, action: action, details: { version_id: version.id })
        version
      end
    end

    private

    def validate_budget_revision!(version)
      if budget_plan
        fields = CampaignVersion::FROZEN_BUDGET_ATTRIBUTES
        original = budget_plan.campaign_version
        changed = fields.any? do |field|
          next false if field == "budget_rupees" && original.daily_schedule? # Derived from the locked daily amounts.

          previous, current = [ original[field], version[field] ]
          previous.is_a?(Array) ? previous.sort != current.sort : previous != current
        end
        return unless changed

        version.errors.add(:base, "The roster, earning dates, budget, schedule, and reward model are locked after activation. Duplicate this campaign to create a new allocation.")
      elsif persisted? && version.budgeted? && versions.exists?(status: "active")
        version.errors.add(:model_version, "cannot switch an existing active campaign to a cash budget. Duplicate it to create a new allocation.")
      else
        return
      end
      raise ActiveRecord::RecordInvalid, version
    end

    def reserve_budget!(version)
      roster = AssignmentRoster.new(version)
      if version.daily_schedule?
        distribution = DailyBudgetDistribution.new(version, roster: roster, reserve: true)
      else
        members = roster.members
        distribution = BudgetDistribution.new(version.model_version, budget_rupees: version.budget_rupees, population: members.size)
      end
      unless distribution.valid?
        distribution.errors.each { |attribute, message| version.errors.add(attribute, message) }
        raise ActiveRecord::RecordInvalid, version
      end

      plan = BudgetPlan.reserve!(version, distribution, members)
      association(:budget_plan).target = plan
    end
  end
end
