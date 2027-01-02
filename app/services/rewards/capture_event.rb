module Rewards
  class CaptureEvent
    def self.login(user)
      return unless user.participant? && user.participant

      record(user.participant, "login", SecureRandom.uuid)
    end

    def self.assignment_start(participant, assignment, date)
      record(participant, "assignment_start", "#{assignment.id}/#{date}", assignment: assignment, source_date: date)
    end

    def self.submission(log)
      capture_source(log.participant_id, "assignment_submit") do
        assignment = log.assignment
        questions = assignment.all_questions_for_date(log.response_date).index_by(&:id)
        responses = log.responses.where(participant_id: log.participant_id, assignment_id: assignment.id,
          response_date: log.response_date, question_id: questions.keys).pluck(:question_id, :answer, :selected_options)
        next if responses.empty? || responses.size != log.assignment_response_ids.size

        question_ids = responses.filter_map do |question_id, answer, options|
          answered = questions.fetch(question_id).checkboxes? ? Array(options).any?(&:present?) : answer.present?
          question_id if answered
        end
        record(log.participant, "assignment_submit", "#{assignment.id}/#{log.response_date}",
          assignment: assignment, source_date: log.response_date, question_ids: question_ids)
      end
    end

    def self.attendance(attendance)
      capture_source(attendance.participant_id, "attendance") do
        program = attendance.training_program
        participant = attendance.participant
        next unless program.institute_id == participant.institute_id

        enrolled = program.all_participants
        present = enrolled.is_a?(Array) ? enrolled.any? { |member| member.id == participant.id } : enrolled.exists?(participant.id)
        next unless present

        record(participant, "attendance", "#{program.id}/#{attendance.date}", source_date: attendance.date)
      end
    end

    def self.eligible_participant?(participant)
      participant&.active? && !participant.deleted? && participant.user&.participant? &&
        participant.user.active_for_authentication? && participant.user.institute_id == participant.institute_id &&
        participant.institute.active?
    end

    def self.record(participant, kind, key, assignment: nil, source_date: nil, question_ids: [])
      event = capture_source(participant.id, kind) do
        participant.lock! if kind == "login"
        next unless eligible_participant?(participant)
        next if assignment && assignment.institute_id != participant.institute_id

        now = ZONE.now
        first_login = kind == "login" && !Event.exists?(participant_id: participant.id, institute_id: participant.institute_id,
          occurred_on: now.to_date, first_login: true)
        Event.create_or_find_by!(participant_id: participant.id, kind: kind, source_key: key) do |row|
          row.assign_attributes(institute_id: participant.institute_id, occurred_at: now, occurred_on: now.to_date,
            first_login: first_login, assignment_id: assignment&.id, assignment_name: assignment&.title,
            source_date: source_date, question_ids: question_ids.uniq)
        end
      end
      return unless event

      ActiveRecord.after_all_transactions_commit do
        enqueue(event) unless event.processed_at?
      end
      event
    end

    def self.capture_source(participant_id, kind, &block)
      Event.transaction(requires_new: true, &block)
    rescue StandardError => e
      Rails.logger.error("Scratch & Win event capture failed participant_id=#{participant_id} kind=#{kind} error=#{e.class}")
      nil
    end

    def self.enqueue(event)
      RewardEventJob.perform_later(event.participant_id)
    rescue StandardError => e
      Rails.logger.error("Scratch & Win enqueue failed event_id=#{event.id} error=#{e.class}")
    end
    private_class_method :record, :enqueue, :capture_source
  end
end
