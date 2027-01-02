module Rewards
  class Card < ApplicationRecord
    self.table_name = "reward_cards"

    belongs_to :wallet, class_name: "Rewards::Wallet"
    belongs_to :event, class_name: "Rewards::Event"
    belongs_to :campaign, class_name: "Rewards::Campaign"
    belongs_to :campaign_version, class_name: "Rewards::CampaignVersion"
    belongs_to :model_version, class_name: "Rewards::ModelVersion"
    has_one :ledger_entry, class_name: "Rewards::LedgerEntry"

    scope :available, ->(now = Time.current) { where(scratched_at: nil).where("expires_at IS NULL OR expires_at > ?", now) }

    def status(now = Time.current)
      return "scratched" if scratched_at?
      return "expired" if expires_at && expires_at <= now

      "available"
    end
  end
end
