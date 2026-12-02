module Rewards
  class Wallet < ApplicationRecord
    self.table_name = "reward_wallets"

    has_many :cards, class_name: "Rewards::Card", inverse_of: :wallet
    has_many :ledger_entries, class_name: "Rewards::LedgerEntry", inverse_of: :wallet
    has_many :payouts, class_name: "Rewards::Payout", inverse_of: :wallet

    def self.for_participant(participant)
      find_by(participant_id: participant.id, institute_id: participant.institute_id)
    end

    def self.open_for!(participant)
      create_or_find_by!(participant_id: participant.id, institute_id: participant.institute_id) do |wallet|
        wallet.participant_name = Rewards.display_name(participant.user)
        wallet.institute_name = participant.institute.name
      end
    end

    def available_cash
      balance_snapshot.last
    end

    def balance_snapshot
      totals = ledger_entries.select(
        "COALESCE(SUM(amount) FILTER (WHERE currency = 'money'), 0) AS money",
        "COALESCE(SUM(amount) FILTER (WHERE currency = 'coins'), 0) AS coins"
      )
      reserved = payouts.open.select("COALESCE(SUM(amount), 0) AS amount")
      self.class.uncached do
        self.class.where(id: id).with(wallet_totals: totals, cash_reserved: reserved)
          .joins("CROSS JOIN wallet_totals CROSS JOIN cash_reserved")
          .pick(Arel.sql("wallet_totals.money"), Arel.sql("wallet_totals.coins"),
            Arel.sql("wallet_totals.money - cash_reserved.amount")).map(&:to_i)
      end
    end
  end
end
