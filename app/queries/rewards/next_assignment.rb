module Rewards
  class NextAssignment
    def initialize(participant, campaigns:, cards:, date:)
      @participant = participant
      @campaigns = campaigns
      @cards = cards
      @date = date
      @today = ZONE.today
    end

    def call
      next_assignment = nil
      @campaigns.each do |version, triggers|
        rules = triggers.slice(*CampaignVersion::ASSIGNMENT_TRIGGERS)
        next if rules.empty? || !version.covers?(@date)

        campaign_cards = @cards.where(campaign_id: version.campaign_id)
        version.visible_linked_assignments(@participant, date: @date, today: @today).each do |assignment|
          next if assignment.id == next_assignment&.id
          next unless assignment.available_for_date?(@participant, @date)

          keys = version.available_trigger_keys(campaign_cards, rules: rules, issued_on: @today, assignment_id: assignment.id)
          next unless can_earn?(assignment, keys, rules)
          return if next_assignment

          next_assignment = assignment
        end
      end
      next_assignment
    end

    private

    def can_earn?(assignment, keys, rules)
      return true if keys.include?("assignment_submit")
      if keys.include?("selected_question")
        question_ids = rules.fetch("selected_question").fetch("question_ids")
        return true if assignment.all_questions_for_date(@date).any? { |question| question_ids.include?(question.id) }
      end

      keys.include?("assignment_start") && !Event.exists?(participant_id: @participant.id, kind: "assignment_start",
        source_key: "#{assignment.id}/#{@date}")
    end
  end
end
