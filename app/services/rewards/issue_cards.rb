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
      today = ZONE.today
      assignment_scope = { today: today, date: event.assignment_id ? event.source_date : event.occurred_on, assignment_id: event.assignment_id }
      possible = CampaignVersion.funded.for_institute(event.institute_id).where(status: "active")
        .where("created_at <= ? AND starts_on <= ? AND ends_on >= ?", event.occurred_at, event.occurred_on, event.occurred_on)
      Campaign.active.where(id: possible.select(:campaign_id)).order(:id).lock.each do |campaign|
        check_request_budget!(deadline)
        current = campaign.current_version
        next unless current&.covers?(today) && current.institute_ids.include?(event.institute_id)
        next unless current.in_assignment_scope?(participant, **assignment_scope)

        version = campaign.versions.where("created_at <= ?", event.occurred_at).order(created_at: :desc, id: :desc).first
        next unless version&.covers?(event.occurred_on) && version.institute_ids.include?(event.institute_id)
        next if event.source_date && !event.source_date.between?(version.starts_on, version.ends_on)
        next unless version.id == current.id || version.in_assignment_scope?(participant, **assignment_scope)

        rules = matched_rules(version, event)
        next if rules.empty?

        model = version.selected_model_version(event.occurred_on)
        section_id = participant.user&.section_id.to_i
        next if version.section_ids.present? && !version.section_ids.include?(section_id)

        entries = campaign.budget_plan&.entries&.where(participant_id: participant.id,
          institute_id: event.institute_id, earning_day: version.earning_day(event.occurred_on))
        entry = if event.assignment_id.present?
          entries&.find_by(assignment_id: event.assignment_id, section_id: section_id) ||
            entries&.find_by(assignment_id: event.assignment_id, section_id: 0) ||
            entries&.find_by(assignment_id: 0, section_id: section_id) ||
            entries&.find_by(assignment_id: 0, section_id: 0)
        else
          entries&.find_by(assignment_id: 0, section_id: section_id) ||
            entries&.find_by(assignment_id: 0, section_id: 0) ||
            entries&.order(Arel.sql("first_card_id IS NOT NULL ASC, assignment_id ASC, section_id ASC"))&.first
        end
        next unless entry

        Match.create_or_find_by!(event: event, campaign_version: version) do |match|
          match.institute_id = event.institute_id
          match.model_version = model
        end
        wallet = Wallet.open_for!(participant)
        card = wallet.with_lock { issue_card(wallet, version, model, event, rules, entry) }
        issued = true if card
      end
      issued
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

    def issue_card(wallet, version, model, event, rules, entry)
      cards = wallet.cards.where(campaign_id: version.campaign_id)
      return if cards.exists?(event_id: event.id)
      eligible_keys = version.available_trigger_keys(cards, rules: rules, issued_on: event.occurred_on, assignment_id: event.assignment_id)
      return if eligible_keys.empty?

      expires_at = version.reveal_by&.next_day&.in_time_zone(ZONE)
      outcome = entry.card_outcome
      card = wallet.cards.create!(event: event, campaign_id: version.campaign_id, campaign_version: version,
        model_version: model, assignment_id: event.assignment_id, assignment_name: event.assignment_name,
        issued_on: event.occurred_on, expires_at: expires_at, trigger_keys: eligible_keys, **outcome)
      entry.update!(first_card: card) unless entry.first_card_id
      card
    end
  end
end
