module Rewards
  class RevealCard
    def self.call(card)
      card.wallet.with_lock do
        card.lock!
        case card.status
        when "expired", "scratched"
          card
        else
          card.update!(scratched_at: Time.current)
          if CURRENCIES.include?(card.outcome_type)
            card.wallet.ledger_entries.create!(card: card, currency: card.outcome_type, amount: card.amount)
          end
          card
        end
      end
    end
  end
end
