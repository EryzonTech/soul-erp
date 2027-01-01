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

    def assignments_by_institute(on: nil)
      scope = assignments
      scope = scope.where("assignments.start_date < ?", on.next_day) if on
      scope.includes(:sections).order(:institute_id, :title, :id).group_by(&:institute_id)
    end

    def sections_for_assignment(assignment)
      return [] unless assignment.assignment_type == "section"

      allowed = @campaign.section_ids
      assignment.sections.select do |section|
        section.institute_id == assignment.institute_id && (allowed.empty? || allowed.include?(section.id))
      end.sort_by { |section| [ section.name.to_s.downcase, section.id ] }
    end

    def members_for_section(assignment, section, on: nil)
      eligible_for_section(assignment, section, on).distinct.pluck("participants.id", "participants.institute_id")
    end

    def count_for_section(assignment, section, on: nil)
      eligible_for_section(assignment, section, on).distinct.count("participants.id")
    end

    def count_for_institute_assignments(institute_id, inst_assignments, on: nil)
      assignment_ids = inst_assignments.select { |a| on.nil? || a.start_date.to_date <= on }.map(&:id)
      return 0 if assignment_ids.empty?

      scope = participant_scope.where(institute_id: institute_id)
      individual = scope.where(<<~SQL.squish, assignment_ids, institute_id)
        EXISTS (
          SELECT 1 FROM assignment_participants
          JOIN assignments ON assignments.id = assignment_participants.assignment_id
          WHERE assignments.id IN (?) AND assignments.assignment_type = 'individual'
            AND assignments.institute_id = ? AND assignment_participants.participant_id = participants.id
        )
      SQL
      section = scope.where(<<~SQL.squish, assignment_ids, institute_id)
        EXISTS (
          SELECT 1 FROM assignment_sections
          JOIN assignments ON assignments.id = assignment_sections.assignment_id
          JOIN sections ON sections.id = assignment_sections.section_id
          WHERE assignments.id IN (?) AND assignments.assignment_type = 'section'
            AND assignments.institute_id = ? AND sections.institute_id = participants.institute_id
            AND sections.id = users.section_id
        )
      SQL
      individual.or(section).distinct.count("participants.id")
    end

    def members_for_assignment(assignment, on: nil)
      eligible_for_assignment(assignment, on).distinct.pluck("participants.id", "participants.institute_id")
    end

    def count_for_assignment(assignment, on: nil)
      eligible_for_assignment(assignment, on).distinct.count("participants.id")
    end

    def members_for_institute(institute_id)
      participant_scope.where(institute_id: institute_id).distinct.pluck("participants.id", "participants.institute_id")
    end

    def count_for_institute(institute_id)
      participant_scope.where(institute_id: institute_id).distinct.count("participants.id")
    end

    def members_in_section(section, on: nil)
      if @campaign.assignment_ids.present?
        eligible(on).where(institute_id: section.institute_id, users: { section_id: section.id })
          .distinct.pluck("participants.id", "participants.institute_id")
      else
        participant_scope.where(institute_id: section.institute_id, users: { section_id: section.id })
          .distinct.pluck("participants.id", "participants.institute_id")
      end
    end

    def count_in_section(section, on: nil)
      if @campaign.assignment_ids.present?
        eligible(on).where(institute_id: section.institute_id, users: { section_id: section.id })
          .distinct.count("participants.id")
      else
        participant_scope.where(institute_id: section.institute_id, users: { section_id: section.id })
          .distinct.count("participants.id")
      end
    end

    private

    def participant_scope
      scope = Participant.active.kept.joins(:user, :institute)
        .merge(User.active.kept.participant).merge(Institute.active)
        .where("users.institute_id = participants.institute_id")
      scope = scope.where(users: { section_id: @campaign.section_ids }) if @campaign.section_ids.present?
      scope
    end

    def eligible(on)
      selected = assignments.select(:id)
      selected = selected.where("assignments.start_date < ?", on.next_day) if on
      scope = participant_scope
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

    def eligible_for_section(assignment, section, on)
      return Participant.none if on && assignment.start_date.to_date > on
      return Participant.none unless section.institute_id == assignment.institute_id

      participant_scope.where(institute_id: assignment.institute_id).where(<<~SQL.squish, assignment.id, assignment.institute_id, section.id)
        EXISTS (
          SELECT 1 FROM assignment_sections
          JOIN assignments ON assignments.id = assignment_sections.assignment_id
          JOIN sections ON sections.id = assignment_sections.section_id
          WHERE assignments.id = ? AND assignments.institute_id = ?
            AND sections.id = ? AND sections.institute_id = participants.institute_id
            AND sections.id = users.section_id
        )
      SQL
    end

    def eligible_for_assignment(assignment, on)
      return Participant.none if on && assignment.start_date.to_date > on

      scope = participant_scope.where(institute_id: assignment.institute_id)
      if assignment.assignment_type == "individual"
        scope.where(<<~SQL.squish, assignment.id, assignment.institute_id)
          EXISTS (
            SELECT 1 FROM assignment_participants
            JOIN assignments ON assignments.id = assignment_participants.assignment_id
            WHERE assignments.id = ? AND assignments.institute_id = ?
              AND assignment_participants.participant_id = participants.id
          )
        SQL
      else
        scope.where(<<~SQL.squish, assignment.id, assignment.institute_id)
          EXISTS (
            SELECT 1 FROM assignment_sections
            JOIN assignments ON assignments.id = assignment_sections.assignment_id
            JOIN sections ON sections.id = assignment_sections.section_id
            WHERE assignments.id = ? AND assignments.institute_id = ?
              AND sections.institute_id = participants.institute_id AND sections.id = users.section_id
          )
        SQL
      end
    end
  end
end
