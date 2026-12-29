module Rewards
  class Model < ApplicationRecord
    self.table_name = "reward_models"

    has_many :versions, class_name: "Rewards::ModelVersion", inverse_of: :model

    validates :name, presence: true, length: { maximum: 120 }
    validates :status, inclusion: { in: %w[draft active inactive] }
    validates :distribution, inclusion: { in: %w[probability budgeted] }
    attr_readonly :distribution

    scope :active, -> { where(status: "active") }
    scope :budgeted, -> { where(distribution: "budgeted") }

    def budgeted?
      distribution == "budgeted"
    end

    def current_version
      versions.order(id: :desc).first
    end

    def save_version!(name:, status:, description:, outcomes:, actor:, expected_version_id: nil,
      budget_rupees: nil, winning_share: nil, coin_share: nil, coin_amount: nil)
      Setting.with_configuration_lock do
        if persisted?
          lock!
          current_id = current_version&.id
          raise StaleRevision.new(current_id) unless current_id && current_id.to_s == expected_version_id.to_s
        end
        previous_status = self.status
        update!(name: name, status: status)
        version = versions.create!(name: name, status: status, description: description, outcomes: outcomes,
          budget_rupees: budget_rupees, winning_share: winning_share, coin_share: coin_share, coin_amount: coin_amount)
        if previous_status == "active" && status != "active" && CampaignVersion.active_using_model?(id)
          errors.add(:status, "is in use by an active campaign")
          raise ActiveRecord::RecordInvalid, self
        end
        action = previous_status.nil? ? "create" : (status == previous_status ? "edit" : status)
        Audit.record!(actor: actor, subject: self, action: action, details: { version_id: version.id })
        version
      end
    end
  end
end
