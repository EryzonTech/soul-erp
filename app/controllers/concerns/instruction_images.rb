module InstructionImages
  extend ActiveSupport::Concern

  included do
    rescue_from QuestionImage::Invalid, QuestionInstructions::Invalid do |error|
      render json: { error: error.message }, status: :unprocessable_entity
    end
  end

  def create
    blob = image_editor.upload(params[:file])
    render json: { id: blob.id }, status: :created
  end

  def preview
    document = QuestionInstructions.parse(params.require(:instructions_json))
    image_editor.resolve(document.image_ids, source_question)
    QuestionAudio.new(current_user, editing_institute_id).resolve(document.audio_ids, source_question)
    render html: helpers.render_instructions(document, source_question&.id, controller_path.split("/").first.to_sym), layout: false
  end

  def show
    blob = image_editor.resolve([ Integer(params[:id], exception: false) ], source_question).first
    send_instruction_image(blob)
  rescue QuestionInstructions::Invalid
    head :not_found
  end

  private

  def source_question
    return if params[:question_id].blank?
    @source_question ||= editable_questions.find(params[:question_id])
  end

  def image_editor
    @image_editor ||= QuestionImage.new(current_user, editing_institute_id)
  end
end
