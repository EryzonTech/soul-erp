class Admin::InstructionImagesController < Admin::BaseController
  include InstructionImages

  private

  def editable_questions
    Question.master
  end

  def editing_institute_id
    nil
  end
end
