module Rewards
  class TodaysWinners
    def initialize(institute_id:, date: ZONE.today, limit: 15)
      @institute_id = institute_id
      @date = date
      @limit = limit
    end

    def entries
      scope
        .includes(:wallet, :campaign_version)
        .order(Arel.sql("CASE WHEN reward_cards.outcome_type = 'money' THEN 0 ELSE 1 END"), amount: :desc, scratched_at: :desc, id: :desc)
        .limit(@limit)
    end

    def summary
      totals = scope.group(:outcome_type).sum(:amount)
      {
        winners_count: scope.distinct.count(:wallet_id),
        cash_total: totals.fetch("money", 0),
        coins_total: totals.fetch("coins", 0)
      }
    end

    private

    def scope
      day_start = @date.in_time_zone(ZONE)
      day_end = @date.next_day.in_time_zone(ZONE)
      Card.joins(:wallet)
        .where(reward_wallets: { institute_id: @institute_id })
        .where(scratched_at: day_start...day_end)
        .where(outcome_type: CURRENCIES)
    end
  end
end
