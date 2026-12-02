module Rewards
  class IssueCards
    class RequestBudgetExceeded < StandardError; end

    def initialize(participant_id)
      @participant_id = participant_id
    end

    def call(through_event_id: nil, deadline: nil)
      loop do
        break if deadline && Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

        result = Event.transaction(requires_new: true) do
          if deadline && Event.connection.open_transactions == 1
            Event.connection.execute("SET LOCAL lock_timeout = '75ms'")
            Event.connection.execute("SET LOCAL statement_timeout = '150ms'")
          end
          participant = Participant.lock.find_by(id: @participant_id)
          pending = Event.pending.where(participant_id: @participant_id)
          pending = pending.where(id: ..through_event_id) if through_event_id
          event = pending.order(:id).lock.first
          next unless event

          issued = CaptureEvent.eligible_participant?(participant) && participant.institute_id == event.institute_id &&
            issue_for(event, participant, deadline: deadline)
          check_request_budget!(deadline)
          event.update!(processed_at: Time.current)
          [ event, issued ]
        end
        break unless result

        event, issued = result
        if issued
          ActiveRecord.after_all_transactions_commit { Rewards::Availability.publish(event.participant_id, event.institute_id) }
        end
        break if event.id == through_event_id
      end
    end

    private

    def check_request_budget!(deadline)
      raise RequestBudgetExceeded if deadline && Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
    end

    def issue_for(event, participant, deadline:)
      issued = false
      possible = CampaignVersion.for_institute(event.institute_id).where(status: "active")
        .where("created_at <= ? AND starts_on <= ? AND ends_on >= ?", event.occurred_at, event.occurred_on, event.occurred_on)
      Campaign.active.where(id: possible.select(:campaign_id)).order(:id).lock.each do |campaign|
        check_request_budget!(deadline)
        current = campaign.current_version
        next unless current&.covers?(ZONE.today) && current.institute_ids.include?(event.institute_id)
        next unless in_live_scope?(current, event, participant)

        version = campaign.versions.where("created_at <= ?", event.occurred_at).order(created_at: :desc, id: :desc).first
        next unless version&.covers?(event.occurred_on) && version.institute_ids.include?(event.institute_id)
        next if event.source_date && !event.source_date.between?(version.starts_on, version.ends_on)
        next unless version.id == current.id || in_live_scope?(version, event, participant)

        rules = matched_rules(version, event)
        next if rules.empty?

        model = version.selected_model_version(event.occurred_on)
        Match.create_or_find_by!(event: event, campaign_version: version) do |match|
          match.institute_id = event.institute_id
          match.model_version = model
        end
        wallet = Wallet.open_for!(participant)
        card = wallet.with_lock { issue_card(wallet, version, model, event, rules) }
        issued = true if card
      end
      issued
    end

    def in_live_scope?(version, event, participant)
      assignments = version.live_assignments.to_a
      return false unless assignments.size == version.assignment_ids.size
      cutoff = assignments.map { |assignment| assignment.end_date.to_date }.min
      return false if cutoff && ZONE.today > cutoff

      if event.assignment_id
        assignment = assignments.find { |candidate| candidate.id == event.assignment_id }
        visible_assignment?(assignment, participant, event.source_date)
      else
        assignments.empty? || assignments.any? { |assignment| visible_assignment?(assignment, participant, event.occurred_on) }
      end
    end

    def visible_assignment?(assignment, participant, date)
      return false unless assignment&.active? && date.between?(assignment.start_date.to_date, assignment.end_date.to_date)
      return false unless assignment.institute_id == participant.institute_id

      if assignment.assignment_type == "individual"
        assignment.assignment_participants.exists?(participant_id: participant.id)
      else
      section = participant.section
      section&.institute_id == participant.institute_id && assignment.assignment_sections.exists?(section_id: section.id)
      end
    end

    def matched_rules(version, event)
      version.triggers.select do |kind, options|
        case kind
        when "first_login"
          event.kind == "login" && event.first_login?
        when "timed_login"
          event.kind == "login" && first_after_time?(event, options.fetch("time"))
        when "selected_question"
          event.kind == "assignment_submit" && event.question_ids.intersect?(options.fetch("question_ids"))
        else
          event.kind == kind
        end
      end
    end

    def first_after_time?(event, time)
      date = event.occurred_on
      hour, minute = time.split(":").map(&:to_i)
      threshold = ZONE.local(date.year, date.month, date.day, hour, minute)
      return false if event.occurred_at < threshold

      !Event.where(kind: "login", participant_id: event.participant_id, institute_id: event.institute_id, occurred_on: date)
        .where("occurred_at >= ? AND id < ?", threshold, event.id).exists?
    end

    def issue_card(wallet, version, model, event, rules)
      cards = wallet.cards.where(campaign_id: version.campaign_id)
      return if cards.exists?(event_id: event.id)
      return if version.daily_cap && cards.where(issued_on: event.occurred_on).count >= version.daily_cap

      eligible_keys = rules.filter_map do |kind, options|
        used = cards.where("? = ANY(trigger_keys)", kind)
        case options.fetch("limit")
        when "day" then used = used.where(issued_on: event.occurred_on)
        when "assignment" then used = used.where(assignment_id: event.assignment_id)
        end
        kind unless used.exists?
      end
      return if eligible_keys.empty?

      expires_at = version.reveal_by&.next_day&.in_time_zone(ZONE)
      wallet.cards.create!(event: event, campaign_id: version.campaign_id, campaign_version: version,
        model_version: model, assignment_id: event.assignment_id, assignment_name: event.assignment_name,
        issued_on: event.occurred_on, expires_at: expires_at, trigger_keys: eligible_keys, **model.draw)
    end
  end
end
