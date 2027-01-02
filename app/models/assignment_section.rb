class AssignmentSection < ApplicationRecord
  belongs_to :assignment
  belongs_to :section

  validate :section_belongs_to_assignment_institute

  private

  def section_belongs_to_assignment_institute
    if assignment && section && assignment.institute_id != section.institute_id
      errors.add(:section, "must belong to the assignment's institute")
    end
  end
end
