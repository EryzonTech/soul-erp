module InstructionAudios
  extend ActiveSupport::Concern

  included do
    rescue_from QuestionAudio::Invalid, QuestionInstructions::Invalid do |error|
      render json: { error: error.message }, status: :unprocessable_entity
    end
  end

  def create
    blob = audio_editor.upload(params[:file])
    render json: { id: blob.id }, status: :created
  end

  def show
    blob = audio_editor.resolve([ Integer(params[:id], exception: false) ], source_question).first
    send_instruction_audio(blob)
  rescue QuestionInstructions::Invalid
    head :not_found
  end

  private

  def source_question
    return if params[:question_id].blank?
    @source_question ||= editable_questions.find(params[:question_id])
  end

  def audio_editor
    @audio_editor ||= QuestionAudio.new(current_user, editing_institute_id)
  end
end
