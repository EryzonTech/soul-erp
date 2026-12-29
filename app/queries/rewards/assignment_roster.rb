module Rewards
  class AssignmentRoster
    def initialize(campaign)
      @campaign = campaign
    end

    def members(on: nil)
      eligible(on).distinct.pluck("participants.id", "participants.institute_id")
    end

    def count(on: nil)
      eligible(on).distinct.count("participants.id")
    end

    def assignments
      scope = @campaign.live_assignments.active
      scope = scope.where("assignments.start_date < ?", @campaign.ends_on.next_day) if @campaign.ends_on
      scope.where("assignments.end_date >= ?", [ @campaign.starts_on, ZONE.today ].compact.max)
    end

    private

    def eligible(on)
      selected = assignments.select(:id)
      selected = selected.where("assignments.start_date < ?", on.next_day) if on
      scope = Participant.active.kept.joins(:user, :institute)
        .merge(User.active.kept.participant).merge(Institute.active)
        .where("users.institute_id = participants.institute_id")
      individual = scope.where(<<~SQL.squish, selected)
        EXISTS (
          SELECT 1 FROM assignment_participants
          JOIN assignments ON assignments.id = assignment_participants.assignment_id
          WHERE assignments.id IN (?) AND assignments.assignment_type = 'individual'
            AND assignments.institute_id = participants.institute_id AND assignment_participants.participant_id = participants.id
        )
      SQL
      section = scope.where(<<~SQL.squish, selected)
        EXISTS (
          SELECT 1 FROM assignment_sections
          JOIN assignments ON assignments.id = assignment_sections.assignment_id
          JOIN sections ON sections.id = assignment_sections.section_id
          WHERE assignments.id IN (?) AND assignments.assignment_type = 'section'
            AND assignments.institute_id = participants.institute_id AND sections.institute_id = participants.institute_id
            AND sections.id = users.section_id
        )
      SQL
      individual.or(section)
    end
  end
end
