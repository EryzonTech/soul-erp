module ParticipantPortal
  class DashboardController < ParticipantPortal::BaseController
    def index
      @training_programs = current_participant.all_training_programs
        .includes(:trainer)
        .order(created_at: :desc)

      @selected_date = params[:date].present? ? Date.parse(params[:date]) : Date.current

      # Get assignments for the selected date
      @assignments = Assignment.for_participant(current_participant)
        .where("? BETWEEN start_date AND end_date", @selected_date)
        .order(created_at: :desc)

      if !supporting_participant? && (event_id = flash[:assignment_reward_event_id])
        flash.delete(:assignment_reward_event_id)
        # Check pending status first so a card issued between these reads still opens.
        @pending_reward_event_id = event_id if Rewards::Event.pending.exists?(id: event_id)
        @earned_reward_card = earned_reward_cards(event_id).first
      end
    end
  end
end
