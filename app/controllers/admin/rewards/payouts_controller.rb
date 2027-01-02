module Admin
  module Rewards
    class PayoutsController < Admin::BaseController
      include RewardReporting

      def index
        response.headers["Cache-Control"] = "no-store"
        @filters = report_filters(:institute_id, :campaign_id, :participant, :status)
        report = ::Rewards::PayoutReport.new(@filters)
        if params[:format] == "xls"
          send_data ::Rewards::PayoutWorkbook.new(report).call, filename: "scratch-and-win-payouts.xls",
            type: "application/vnd.ms-excel; charset=utf-8"
        else
          @eligible = report.eligible.page(params[:eligible_page]).per(30)
          records = report.history
          @open_payouts = records.where(status: ::Rewards::Payout::OPEN_STATUSES).page(params[:open_page]).per(30)
          @history = records.where.not(status: ::Rewards::Payout::OPEN_STATUSES).page(params[:payout_page]).per(30)
          @balances = report.balances(@open_payouts.map(&:wallet_id) + @history.map(&:wallet_id))
          if @open_payouts.any?
            @operator_names = ::Rewards::Payout.active_operators.select(:id, :first_name, :last_name, :username).order(:id).index_by(&:id).transform_values do |operator|
              [ operator.first_name, operator.last_name ].compact_blank.join(" ").presence || operator.username.presence || "Admin ##{operator.id}"
            end
          end
          @institutes = Institute.order(:name).pluck(:name, :id)
          @campaigns = ::Rewards::Campaign.order(:name).pluck(:name, :id)
          @threshold = ::Rewards::Setting.cash_threshold
        end
      end

      def threshold
        value = params[:amount].to_s
        unless value.match?(/\A\d{1,10}(?:\.\d{1,2})?\z/)
          raise ::Rewards::ManagePayout::InvalidTransition, "Enter a threshold in rupees with up to two decimal places."
        end

        ::Rewards::Setting.change_threshold!((BigDecimal(value) * 100).to_i, actor: current_user)
        redirect_to admin_rewards_payouts_path, notice: "Cash payout threshold saved.", status: :see_other
      rescue ActiveRecord::RecordInvalid, ::Rewards::ManagePayout::InvalidTransition => e
        redirect_to admin_rewards_payouts_path, alert: e.message, status: :see_other
      end

      def create
        wallet = ::Rewards::Wallet.find(params.require(:wallet_id))
        payout = ::Rewards::ManagePayout.reserve!(wallet, actor: current_user)
        redirect_to admin_rewards_payouts_path(anchor: "payout-#{payout.id}"), notice: "Payout reserved.", status: :see_other
      rescue ActiveRecord::RecordInvalid, ::Rewards::ManagePayout::InvalidTransition => e
        redirect_to admin_rewards_payouts_path, alert: e.message, status: :see_other
      end

      def update
        payout = ::Rewards::Payout.find(params[:id])
        details = params.require(:reward_payout).permit(:action, :remarks, :reference, :paid_on, :confirm_unmade, :next_operator_id, :confirm_handoff)
        ::Rewards::ManagePayout.transition!(payout, action: details[:action], actor: current_user, remarks: details[:remarks],
          reference: details[:reference], paid_on: report_date(details[:paid_on]), confirm_unmade: details[:confirm_unmade] == "1",
          next_operator_id: Integer(details[:next_operator_id].to_s, exception: false), confirm_handoff: details[:confirm_handoff] == "1")
        notice = details[:action] == "pay" ? "UPI transfer recorded." : "Payout updated."
        redirect_to admin_rewards_payouts_path(anchor: "payout-#{payout.id}"), notice: notice, status: :see_other
      rescue ActiveRecord::RecordInvalid, ::Rewards::ManagePayout::InvalidTransition => e
        redirect_to admin_rewards_payouts_path(anchor: "payout-#{payout.id}"), alert: e.message, status: :see_other
      end
    end
  end
end
