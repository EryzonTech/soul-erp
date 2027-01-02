module Rewards
  module Availability
    REQUEST_BUDGET = 0.25

    def self.deliver(event)
      return unless event&.previously_new_record?

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + REQUEST_BUDGET
      IssueCards.new(event.participant_id).call(through_event_id: event.id, deadline: deadline)
      event.id
    rescue StandardError => error
      Rails.logger.warn("Scratch & Win immediate issuance delayed event_id=#{event.id} error=#{error.class}")
      event.id
    end

    def self.stream(participant_id, institute_id)
      "reward-availability:#{institute_id}:#{participant_id}"
    end

    def self.publish(participant_id, institute_id)
      ActionCable.server.broadcast(stream(participant_id, institute_id), { changed: true })
    rescue StandardError => error
      Rails.logger.warn("Scratch & Win availability notification failed participant_id=#{participant_id} error=#{error.class}")
    end
  end
end
