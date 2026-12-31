class ParticipantPortal::InstructionAudiosController < ParticipantPortal::BaseController
  def show
    student = current_participant
    question = Question.where(institute_id: [ nil, student.institute_id ]).find(params[:question_id])
    return head :not_found unless can_read_instructions?(student, question)

    send_instruction_audio(question.instruction_audios.blobs.find(params[:id]))
  end

  private

  def can_read_instructions?(student, question)
    return true if student.assignment_responses.exists?(question_id: question.id)

    assignments = question.assignments.where(institute_id: student.institute_id)
    assignments.any? do |assignment|
      assignment.participant_id == student.id || assignment.participants.exists?(student.id) || assignment.available_for?(student)
    end
  end
end
