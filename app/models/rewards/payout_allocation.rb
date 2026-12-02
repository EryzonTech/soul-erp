module Rewards
  class PayoutAllocation < ApplicationRecord
    self.table_name = "reward_payout_allocations"

    belongs_to :payout, class_name: "Rewards::Payout", inverse_of: :allocations
    belongs_to :ledger_entry, class_name: "Rewards::LedgerEntry"

    def readonly?
      persisted?
    end
  end
end
