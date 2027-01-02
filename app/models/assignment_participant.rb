class AssignmentParticipant < ApplicationRecord
  belongs_to :assignment
  belongs_to :participant

  validate :participant_belongs_to_assignment_institute

  private

  def participant_belongs_to_assignment_institute
    if assignment && participant && assignment.institute_id != participant.institute_id
      errors.add(:participant, "must belong to the assignment's institute")
    end
  end
end
