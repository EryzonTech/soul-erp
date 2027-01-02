class InstituteAdmin::InstructionImagesController < InstituteAdmin::BaseController
  include InstructionImages

  private

  def editable_questions
    Question.institute_and_master.where(institute_id: [ nil, current_institute.id ])
  end

  def editing_institute_id
    current_institute.id
  end
end
