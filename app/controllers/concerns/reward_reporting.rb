module RewardReporting
  private

  def report_filters(*keys)
    filters = params.permit(*keys, :from, :to).to_h.symbolize_keys
    %i[institute_id campaign_id assignment_id].each do |key|
      filters[key] = Integer(filters[key], exception: false) if filters[key].present?
    end
    filters.merge(from: report_date(params[:from]), to: report_date(params[:to]))
  end

  def report_date(value)
    return if value.blank?

    Date.iso8601(value.to_s)
  rescue ArgumentError
    nil
  end

  def load_reward_reports(institute_id:, filter_path:)
    @filter_path = filter_path
    @filters = report_filters(:institute_id, :campaign_id, :assignment_id, :period)
    query = Rewards::Reports.new(institute_id: institute_id, filters: @filters)
    @campaign_rows = query.campaigns(params[:campaign_page])
    @participant_rows = query.participants(params[:participant_page])
    @rankings = query.rankings(@filters[:period])
    wallet_ids = @participant_rows.map(&:wallet_id) + @rankings.values.flat_map(&:keys)
    @wallets = Rewards::Wallet.where(id: wallet_ids).index_by(&:id)
    @balances = Rewards::LedgerEntry.where(wallet_id: @participant_rows.map(&:wallet_id)).group(:wallet_id, :currency).sum(:amount)
    @campaign_versions = Rewards::CampaignVersion.where(id: @campaign_rows.map(&:campaign_version_id)).index_by(&:id)
    @model_versions = Rewards::ModelVersion.where(id: @campaign_rows.map(&:model_version_id)).index_by(&:id)
    loaded_institutes = @campaign_rows.map(&:institute_id)
    @institute_names = Institute.where(id: loaded_institutes).pluck(:id, :name).to_h
    missing = loaded_institutes.uniq - @institute_names.keys
    if missing.any?
      @institute_names.merge!(Rewards::Wallet.where(institute_id: missing).group(:institute_id).minimum(:institute_name))
    end
    catalog = Rewards::CampaignVersion.latest
    catalog = catalog.for_institute(institute_id) if institute_id
    @campaign_options = catalog.order(:name).pluck(:name, :campaign_id)
    @institutes = Institute.order(:name).pluck(:name, :id) if institute_id.nil? || filter_path == admin_rewards_reports_path
  end
end
