module Rewards
  class Campaign < ApplicationRecord
    self.table_name = "reward_campaigns"

    has_many :versions, class_name: "Rewards::CampaignVersion", inverse_of: :campaign

    validates :name, presence: true, length: { maximum: 120 }
    validates :status, inclusion: { in: %w[draft active inactive] }

    scope :active, -> { where(status: "active") }

    def current_version
      versions.order(created_at: :desc, id: :desc).first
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
        update!(name: version.name, status: version.status)
        version.campaign = self
        version.save!
        # The admin overlap check can abort this revision while the configuration lock is held.
        yield version if block_given? && version.status == "active"
        action = previous_status.nil? ? "create" : (status == previous_status ? "edit" : status)
        Audit.record!(actor: actor, subject: self, action: action, details: { version_id: version.id })
        version
      end
    end
  end
end
