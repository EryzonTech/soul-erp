class Admin::InstructionAudiosController < Admin::BaseController
  include InstructionAudios

  private

  def editable_questions
    Question.master
  end

  def editing_institute_id
    nil
  end
end
