module Rewards
  class LedgerEntry < ApplicationRecord
    self.table_name = "reward_ledger_entries"

    belongs_to :wallet, class_name: "Rewards::Wallet", inverse_of: :ledger_entries
    belongs_to :card, class_name: "Rewards::Card", optional: true
    belongs_to :payout, class_name: "Rewards::Payout", optional: true

    def readonly?
      persisted?
    end
  end
end
