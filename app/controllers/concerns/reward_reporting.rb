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

  def render_reward_reports(institute_id:, filter_path:)
    response.headers["Cache-Control"] = "no-store"
    respond_to do |format|
      format.html do
        load_reward_reports(institute_id: institute_id, filter_path: filter_path, paginated: true)
        render "rewards/reports"
      end
      format.pdf do
        load_reward_reports(institute_id: institute_id, filter_path: filter_path, paginated: false)
        send_reward_report_pdf(institute_id)
      end
    end
  end

  def send_reward_report_pdf(institute_id)
    institute_name = Institute.where(id: institute_id).pick(:name) || @institute_names[institute_id] if institute_id
    html = render_to_string(template: "rewards/reports/print", formats: [ :html ], layout: false,
      locals: { institute_name: institute_name.presence || (institute_id ? "Institute ##{institute_id}" : "All institutes") })
    footer = <<~HTML
      <div style="box-sizing:border-box;width:100%;padding:0 12mm;color:#655c71;font:9px sans-serif;text-align:right">
        Page <span class="pageNumber"></span> of <span class="totalPages"></span>
      </div>
    HTML
    pdf = FerrumPdfGenerator.render(html, landscape: true, display_header_footer: true, header_template: "<span></span>",
      footer_template: footer, margin_top: 0.45, margin_bottom: 0.6, margin_left: 0.45, margin_right: 0.45)
    send_data pdf, filename: "scratch-and-win-report-#{Rewards::ZONE.today.iso8601}.pdf", type: "application/pdf"
  end

  def load_reward_reports(institute_id:, filter_path:, paginated:)
    @filter_path = filter_path
    @filters = report_filters(:institute_id, :campaign_id, :assignment_id, :period)
    query = Rewards::Reports.new(institute_id: institute_id, filters: @filters)
    @campaign_rows = query.campaigns(params[:campaign_page], paginated: paginated)
    @participant_rows = query.participants(params[:participant_page], paginated: paginated)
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
    if paginated && (institute_id.nil? || filter_path == admin_rewards_reports_path)
      @institutes = Institute.order(:name).pluck(:name, :id)
    end
  end
end
