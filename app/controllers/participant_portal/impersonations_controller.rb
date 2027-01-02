module ParticipantPortal
  class ImpersonationsController < ApplicationController
    def destroy
      visit = ParticipantSupportSession.for_admin(current_user, session.delete(:participant_support_id))
      return redirect_to root_path, status: :see_other unless visit

      authorized = visit.authorized?(current_user, session[:admin_institute_id])
      visit.finish!(authorized ? "returned" : "revoked")
      return redirect_to root_path, status: :see_other unless authorized

      destination = case visit.origin
      when "master"
        admin_institute_participants_path(visit.institute_id, visit.filters)
      when "detail"
        institute_admin_participant_path(visit.participant_id)
      else
        institute_admin_participants_path(visit.filters)
      end
      redirect_to destination, status: :see_other
    end
  end
end
