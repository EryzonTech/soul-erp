module ApplicationCable
  class Connection < ActionCable::Connection::Base
    identified_by :current_user

    def connect
      self.current_user = request.env["warden"]&.user(:user)
      reject_unauthorized_connection unless current_user&.active_for_authentication?
    end

    def viewing_student?
      request.session[:viewing_student_id].present?
    end
  end
end
