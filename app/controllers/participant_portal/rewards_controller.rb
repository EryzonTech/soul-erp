module ParticipantPortal
  class RewardsController < BaseController
    before_action :require_own_reward_view
    before_action :load_wallet, except: :available

    def show
      requested_card_id = Integer(params[:open_card].to_s, exception: false)
      @card_to_open = cards.available.find_by(id: requested_card_id) if requested_card_id && !supporting_participant?
      load_dashboard
      @highlight = cards.where.not(scratched_at: nil).find_by(id: params[:revealed]) if params[:revealed].present?
      respond_to do |format|
        format.html
        format.turbo_stream do
          render turbo_stream: turbo_stream.update("participant-rewards-dashboard", partial: "dashboard")
        end
      end
    end

    def available
      return assignment_card_availability if params[:assignment_event_id].present?

      card_id = latest_available_reward_id
      render json: { card_id: card_id, scratch_url: card_id && participant_portal_rewards_path(open_card: card_id, anchor: "reward-card-list") }
    end

    def reveal
      card = ::Rewards::RevealCard.call(cards.find(params[:id]))
      respond_to do |format|
        format.turbo_stream do
          @revealed_card = card
          @fresh_reveal = card.saved_change_to_scratched_at?
          @update_dashboard = params[:inline] != "true"
          load_dashboard if @update_dashboard
        end
        format.html do
          if card.status == "expired"
            redirect_to participant_portal_rewards_path, alert: "This card has expired.", status: :see_other
          else
            redirect_to participant_portal_rewards_path(revealed: card.id, anchor: "reward-result"), status: :see_other
          end
        end
        format.json do
          if card.status == "expired"
            render json: { status: "expired" }, status: :gone
          else
            render json: { status: "scratched", outcome: card.outcome_type, amount: card.amount, category: card.category }
          end
        end
      end
    end

    private

    def assignment_card_availability
      participant = own_participant
      event = Rewards::Event.find_by!(id: params[:assignment_event_id], kind: "assignment_submit",
        participant_id: participant.id, institute_id: participant.institute_id)
      card = earned_reward_cards(event.id).first
      if card
        render turbo_stream: turbo_stream.replace("assignment-scratch-card", partial: "assignment_scratch_card", locals: { card: card })
      else
        head(event.processed_at? ? :no_content : :accepted)
      end
    end

    def load_dashboard
      @earning_campaigns = earning_campaigns
      if !supporting_participant? && @earning_campaigns.any? && latest_available_reward_id.nil?
        @earning_assignment_date = Date.current
        @next_earning_assignment = ::Rewards::NextAssignment.new(own_participant,
          campaigns: @earning_campaigns, cards: cards, date: @earning_assignment_date).call
      end
      @cash_balance, @coin_balance, @available_cash = @wallet&.balance_snapshot || [ 0, 0, 0 ]
      winners_query = ::Rewards::TodaysWinners.new(institute_id: own_participant.institute_id)
      @todays_winners = winners_query.entries
      @todays_winners_summary = winners_query.summary
      ordered_cards = cards.includes(:campaign_version)
      if @card_to_open
        ordered_cards = ordered_cards.order(Arel.sql("(reward_cards.id = #{@card_to_open.id.to_i}) DESC"))
      end
      @cards = ordered_cards.order(Arel.sql("(scratched_at IS NULL AND (expires_at IS NULL OR expires_at > CURRENT_TIMESTAMP)) DESC"), id: :desc)
        .page(@card_to_open ? 1 : params[:card_page]).per(8)
      @entries = ::Rewards::CURRENCIES.index_with do |currency|
        ledger.where(currency: currency).includes(card: :campaign_version, payout: { allocations: { ledger_entry: { card: :campaign_version } } })
          .order(id: :desc).page(params["#{currency}_page"]).per(10)
      end
    end

    def earning_campaigns
      participant = own_participant
      return [] unless ::Rewards::CaptureEvent.eligible_participant?(participant)

      today = ::Rewards::ZONE.today
      ::Rewards::CampaignVersion.latest.funded.for_institute(participant.institute_id).where(status: "active")
        .where("starts_on <= ? AND ends_on >= ?", today, today).order(:ends_on, :name, :id).filter_map do |version|
          triggers = version.applicable_triggers_for(participant, date: today)
          [ version, triggers ] if triggers.present?
        end
    end

    def cards
      @wallet ? @wallet.cards : ::Rewards::Card.none
    end

    def ledger
      @wallet ? @wallet.ledger_entries : ::Rewards::LedgerEntry.none
    end

    def require_own_reward_view
      return head :forbidden if viewing_as_student?

      response.headers["Cache-Control"] = "no-store"
    end

    def load_wallet
      @wallet = ::Rewards::Wallet.for_participant(own_participant)
    end
  end
end
