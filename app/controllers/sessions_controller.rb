class SessionsController < Devise::SessionsController
  def destroy
    ParticipantSupportSession.for_admin(current_user, session.delete(:participant_support_id))&.finish!("logout")
    super
  end

  def create
    super do |user|
      event_id = Rewards::Availability.deliver(Rewards::CaptureEvent.login(user))
      flash[:earned_reward_event_id] = event_id if event_id
    rescue StandardError => e
      Rails.logger.error("Scratch & Win login capture failed user_id=#{user.id} error=#{e.class}")
    end
  end
end
