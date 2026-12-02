module Rewards
  class PayoutReport
    def initialize(filters)
      @filters = filters
    end

    def eligible
      return Wallet.none if @filters[:status].present? && @filters[:status] != "eligible"

      balances = LedgerEntry.where(currency: "money").group(:wallet_id).select(:wallet_id, "SUM(amount) AS cash_balance")
      candidates = wallets.with(balances: balances).joins("INNER JOIN balances ON balances.wallet_id = reward_wallets.id")
        .where("balances.cash_balance >= ?", Setting.cash_threshold).where.not(id: Payout.open.select(:wallet_id))
      if @filters[:campaign_id].present? || @filters[:from] || @filters[:to]
        credits = LedgerEntry.joins(:card).where(currency: "money")
        paid = PayoutAllocation.joins(:payout).where(reward_payouts: { status: "paid" }).select(:ledger_entry_id)
        credits = filter_credit_date(credits.where.not(id: paid))
        credits = credits.where(reward_cards: { campaign_id: @filters[:campaign_id] }) if @filters[:campaign_id].present?
        candidates = candidates.where(id: credits.select(:wallet_id))
      end
      candidates.select("reward_wallets.*", "balances.cash_balance").order(:participant_name, :id)
    end

    def history
      return Payout.none if @filters[:status] == "eligible"

      payouts = Payout.where(wallet_id: wallets.select(:id))
      payouts = payouts.where(status: @filters[:status]) if @filters[:status].present?
      if @filters[:campaign_id].present?
        applied = PayoutAllocation.joins(ledger_entry: :card).where(reward_cards: { campaign_id: @filters[:campaign_id] })
        payouts = payouts.where(id: applied.select(:payout_id))
      end
      date_sql = "COALESCE(paid_on, (created_at AT TIME ZONE 'UTC' AT TIME ZONE 'Asia/Kolkata')::date)"
      payouts = payouts.where("#{date_sql} >= ?", @filters[:from]) if @filters[:from]
      payouts = payouts.where("#{date_sql} <= ?", @filters[:to]) if @filters[:to]
      payouts.includes(:wallet, allocations: { ledger_entry: { card: :campaign_version } }).order(created_at: :desc, id: :desc)
    end

    def balances(wallet_ids)
      LedgerEntry.where(wallet_id: wallet_ids, currency: "money").group(:wallet_id).sum(:amount)
    end

    private

    def wallets
      wallets = Wallet.all
      wallets = wallets.where(institute_id: @filters[:institute_id]) if @filters[:institute_id].present?
      if @filters[:participant].present?
        search = @filters[:participant]
        wallets = wallets.where("participant_name ILIKE ? OR participant_id::text = ?",
          "%#{Wallet.sanitize_sql_like(search)}%", search)
      end
      wallets
    end

    def filter_credit_date(credits)
      if @filters[:from]
        credits = credits.where("reward_ledger_entries.created_at >= ?", @filters[:from].in_time_zone(ZONE))
      end
      if @filters[:to]
        credits = credits.where("reward_ledger_entries.created_at < ?", @filters[:to].next_day.in_time_zone(ZONE))
      end
      credits
    end
  end
end
