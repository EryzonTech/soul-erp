module ParticipantSupport
  extend ActiveSupport::Concern

  private

  def start_participant_support(institute, participant_id, origin, filters)
    existing = ParticipantSupportSession.for_admin(current_user, session[:participant_support_id])
    if existing&.authorized?(current_user, session[:admin_institute_id])
      return redirect_to participant_portal_root_path, alert: "Return to Admin before selecting another participant.", status: :see_other
    end
    existing&.finish!("revoked")
    session.delete(:participant_support_id)

    participant = institute&.participants&.find_by(id: participant_id)
    return head :forbidden unless ParticipantSupportSession.eligible?(current_user, participant, institute)

    visit = ParticipantSupportSession.create!(admin: current_user, institute: institute, participant: participant,
      origin: origin, filters: filters, expires_at: 30.minutes.from_now)
    session[:participant_support_id] = visit.id
    redirect_to participant_portal_root_path, status: :see_other
  end
end
