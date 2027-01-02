class QuestionAudio
  class Invalid < StandardError; end

  LIMIT = 15.megabytes
  PREFIX = "question-instructions-audio/"
  FORMATS = {
    "audio/mpeg" => "mp3",
    "audio/mp3" => "mp3",
    "audio/wav" => "wav",
    "audio/x-wav" => "wav",
    "audio/wave" => "wav",
    "audio/ogg" => "ogg",
    "application/ogg" => "ogg",
    "audio/webm" => "webm",
    "video/webm" => "webm",
    "audio/mp4" => "m4a",
    "audio/x-m4a" => "m4a",
    "audio/aac" => "aac"
  }.freeze

  def initialize(user, institute_id)
    @owner = { "instruction_user" => user.id, "instruction_institute" => institute_id }
  end

  def upload(file)
    unless file.is_a?(ActionDispatch::Http::UploadedFile) && file.size.between?(1, LIMIT)
      raise Invalid, "Choose or record an audio clip up to 15 MB."
    end

    file.rewind
    mime = Marcel::MimeType.for(file.tempfile, name: file.original_filename)
    format = FORMATS[mime]
    raise Invalid, "Choose an MP3, WAV, OGG, M4A or WebM audio file." unless format

    file.rewind
    content_type = mime == "video/webm" ? "audio/webm" : mime
    ActiveStorage::Blob.create_and_upload!(
      key: PREFIX + SecureRandom.base58(28),
      io: file.tempfile,
      filename: "instruction.#{format}",
      content_type: content_type,
      identify: false,
      metadata: @owner
    )
  end

  def resolve(ids, question)
    return [] if ids.empty?

    existing = question ? question.instruction_audios.blobs.index_by(&:id).slice(*ids) : {}
    return existing.values if existing.size == ids.size

    pending = ActiveStorage::Blob.unattached.where("key LIKE ?", "#{PREFIX}%")
      .where(id: ids - existing.keys, created_at: 24.hours.ago..)
      .select { |blob| blob.metadata.slice(*@owner.keys) == @owner }
    audios = existing.values + pending
    raise QuestionInstructions::Invalid, "An audio clip is unavailable. Remove it and upload or record it again." if audios.size != ids.size

    audios
  end
end
