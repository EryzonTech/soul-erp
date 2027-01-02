class RewardAvailabilityChannel < ActionCable::Channel::Base
  def subscribed
    participant = current_user.participant if current_user.participant?
    return reject if connection.viewing_student? || !Rewards::CaptureEvent.eligible_participant?(participant)

    stream_from Rewards::Availability.stream(participant.id, participant.institute_id)
  end
end
