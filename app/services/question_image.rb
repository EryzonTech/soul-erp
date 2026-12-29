require "open3"

class QuestionImage
  class Invalid < StandardError; end
  LIMIT = 5.megabytes
  PREFIX = "question-instructions/"
  FORMATS = { "image/jpeg" => "jpeg", "image/png" => "png", "image/webp" => "webp" }.freeze

  def initialize(user, institute_id)
    @owner = { "instruction_user" => user.id, "instruction_institute" => institute_id }
  end

  def upload(file)
    raise Invalid, "Choose an image up to 5 MB." unless file.is_a?(ActionDispatch::Http::UploadedFile) && file.size.between?(1, LIMIT)
    mime = Marcel::MimeType.for(file.tempfile)
    format = FORMATS[mime]
    raise Invalid, "Choose a JPEG, PNG or WebP image." unless format
    # Decode only the detected raster format. Re-encode a single frame without metadata.
    file.rewind
    data, _, status = Open3.capture3("convert", "-limit", "time", "15", "-limit", "memory", "128MiB",
      "-limit", "map", "256MiB", "-limit", "disk", "0", "-limit", "width", "10000",
      "-limit", "height", "10000", "#{format}:-[0]", "-auto-orient", "-strip", "-resize", "2400x2400>",
      "#{format}:-", stdin_data: file.read, binmode: true)
    raise Invalid, "Could not read this image. Try a smaller JPEG, PNG or WebP." unless status.success? && data.bytesize.between?(1, LIMIT)

    ActiveStorage::Blob.create_and_upload!(key: PREFIX + SecureRandom.base58(28),
      io: StringIO.new(data), filename: "instruction.#{format}",
      content_type: mime, identify: false, metadata: @owner)
  rescue Errno::ENOENT
    raise Invalid, "Image processing is unavailable. Contact your administrator."
  end

  def resolve(ids, question)
    return [] if ids.empty?

    # Existing media belongs to the question being edited. New media must be the
    # current author's unclaimed uploads in the same editing context.
    existing = question ? question.instruction_images.blobs.index_by(&:id).slice(*ids) : {}
    return existing.values if existing.size == ids.size

    pending = ActiveStorage::Blob.unattached.where("key LIKE ?", "#{PREFIX}%")
      .where(id: ids - existing.keys, created_at: 24.hours.ago..)
      .select { |blob| blob.metadata.slice(*@owner.keys) == @owner }
    images = existing.values + pending
    raise QuestionInstructions::Invalid, "An image is unavailable. Remove it and upload it again." if images.size != ids.size
    images
  end
end
