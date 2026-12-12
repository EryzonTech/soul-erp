module Rewards
  class Reports
    PAGE_SIZE = 30
    PERIODS = { "today" => "Today", "last_week" => "Last Week", "last_month" => "Last Month" }.freeze

    def initialize(institute_id:, filters:)
      @institute_id = institute_id
      @filters = filters
    end

    def campaigns(page = nil, paginated: true)
      qualified = Match.joins(:event)
      qualified = qualified.where(institute_id: @institute_id) if @institute_id
      qualified = qualified.joins(:campaign_version)
      qualified = filter(qualified, CampaignVersion.arel_table[:campaign_id], Event.arel_table, :occurred_on)
      grouped = qualified.group("reward_matches.campaign_version_id", "reward_matches.model_version_id",
        "reward_matches.institute_id", "reward_events.assignment_id")
      eligible = grouped.select(
        "reward_matches.campaign_version_id, reward_matches.model_version_id, reward_matches.institute_id, reward_events.assignment_id",
        "COUNT(DISTINCT reward_events.participant_id) AS eligible_count", "MAX(reward_events.assignment_name) AS assignment_name"
      )
      card_stats = cards.group("reward_cards.campaign_version_id", "reward_cards.model_version_id", "reward_wallets.institute_id",
        "reward_cards.assignment_id").select(
        "reward_cards.campaign_version_id, reward_cards.model_version_id, reward_wallets.institute_id, reward_cards.assignment_id",
        *card_metrics
      )
      join = <<~SQL.squish
        LEFT JOIN issued ON issued.campaign_version_id = eligible.campaign_version_id
          AND issued.model_version_id = eligible.model_version_id
          AND issued.institute_id = eligible.institute_id
          AND issued.assignment_id IS NOT DISTINCT FROM eligible.assignment_id
      SQL
      relation = Match.with(eligible: eligible, issued: card_stats).from("eligible").joins(join)
        .select("eligible.*", "issued.issued_count", "issued.scratched_count", "issued.expired_count", "issued.money", "issued.coins")
        .order(Arel.sql("eligible.campaign_version_id DESC, eligible.model_version_id, eligible.institute_id, eligible.assignment_id"))
      paginated ? paginate(relation, page) : relation
    end

    def participants(page = nil, paginated: true)
      relation = cards.group("reward_cards.wallet_id", "reward_cards.assignment_id").select(
        "reward_cards.wallet_id, reward_cards.assignment_id", "MAX(reward_cards.assignment_name) AS assignment_name", *card_metrics
      ).order(Arel.sql("reward_cards.wallet_id, reward_cards.assignment_id"))
      rows = Card.from(relation, :participant_stats).select("participant_stats.*")
        .order(Arel.sql("participant_stats.wallet_id, participant_stats.assignment_id"))
      paginated ? paginate(rows, page) : rows
    end

    def rankings(period)
      dates = case period
      when "last_week" then (ZONE.today.beginning_of_week - 7)..(ZONE.today.beginning_of_week - 1)
      when "last_month" then (ZONE.today.beginning_of_month << 1)..(ZONE.today.beginning_of_month - 1)
      else ZONE.today..ZONE.today
      end
      times = dates.begin.in_time_zone(ZONE)...dates.end.next_day.in_time_zone(ZONE)
      entries = LedgerEntry.joins(:wallet, :card).where(created_at: times).where("reward_ledger_entries.amount > 0")
      entries = entries.where(reward_wallets: { institute_id: @institute_id }) if @institute_id
      entries = entries.where(reward_cards: { campaign_id: @filters[:campaign_id] }) if @filters[:campaign_id].present?
      entries = entries.where(reward_cards: { assignment_id: @filters[:assignment_id] }) if @filters[:assignment_id].present?
      CURRENCIES.index_with do |currency|
        entries.where(currency: currency).group(:wallet_id).order(Arel.sql("SUM(reward_ledger_entries.amount) DESC"), :wallet_id)
          .limit(5).sum(:amount)
      end
    end

    private

    def cards
      scoped = Card.joins(:wallet).left_joins(:ledger_entry)
      scoped = scoped.where(reward_wallets: { institute_id: @institute_id }) if @institute_id
      filter(scoped, Card.arel_table[:campaign_id], Card.arel_table, :issued_on)
    end

    def card_metrics
      [
        "COUNT(*) AS issued_count", "COUNT(reward_cards.scratched_at) AS scratched_count",
        "COUNT(*) FILTER (WHERE reward_cards.scratched_at IS NULL AND reward_cards.expires_at <= CURRENT_TIMESTAMP) AS expired_count",
        "COALESCE(SUM(reward_ledger_entries.amount) FILTER (WHERE reward_ledger_entries.currency = 'money'), 0) AS money",
        "COALESCE(SUM(reward_ledger_entries.amount) FILTER (WHERE reward_ledger_entries.currency = 'coins'), 0) AS coins"
      ]
    end

    def filter(relation, campaign, source, date)
      relation = relation.where(campaign.eq(@filters[:campaign_id])) if @filters[:campaign_id].present?
      relation = relation.where(source[:assignment_id].eq(@filters[:assignment_id])) if @filters[:assignment_id].present?
      relation = relation.where(source[date].gteq(@filters[:from])) if @filters[:from]
      relation = relation.where(source[date].lteq(@filters[:to])) if @filters[:to]
      relation
    end

    def paginate(relation, page)
      relation.page(page).per(PAGE_SIZE).without_count
    end
  end
end
