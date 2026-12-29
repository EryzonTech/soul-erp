# Only the document subset of Quill Deltas is stored. Never accept client HTML or iframe sources.
class QuestionInstructions
  class Invalid < StandardError; end

  INLINE = %w[bold italic underline strike].freeze
  attr_reader :ops

  def self.for(question)
    return new(question.instructions_delta) if question.instructions_delta
    new("ops" => [ { "insert" => "#{question.description.to_s.chomp}\n" } ])
  end

  def self.parse(json)
    new(JSON.parse(json))
  rescue JSON::ParserError, TypeError
    raise Invalid, "Could not read the instructions. Please reload the editor."
  end

  def self.http_url?(url)
    return false unless url.is_a?(String) && url.match?(%r{\Ahttps?://}i)
    uri = URI.parse(url)
    uri.is_a?(URI::HTTP) && uri.host.present? && !uri.userinfo
  rescue URI::InvalidURIError
    false
  end

  def initialize(delta)
    raise Invalid, "Invalid instructions." unless delta.is_a?(Hash) && delta["ops"].is_a?(Array)
    @ops = delta["ops"]
    @ops.each do |op|
      raise Invalid, "Unsupported instruction content." unless op.is_a?(Hash) && (op.keys - %w[insert attributes]).empty?
      if op["insert"].is_a?(String)
        validate_formats(op.fetch("attributes", {}))
      else
        validate_image(op)
      end
    end
  end

  def delta
    { "ops" => ops }
  end

  def image_ids
    ops.filter_map { |op| op.dig("insert", "questionImage", "id") unless op["insert"].is_a?(String) }.uniq
  end

  def empty?
    ops.all? { |op| op["insert"].is_a?(String) && op["insert"].blank? }
  end

  # Quill splits a single hyperlink whenever formatting changes inside its label.
  # Group its text fragments for both participant rendering and plain-text exports.
  def runs
    ops.chunk_while do |left, right|
      link = left.dig("attributes", "link")
      link && link == right.dig("attributes", "link") &&
        !left["insert"].include?("\n") && !right["insert"].include?("\n")
    end
  end

  def plain_text
    runs.map do |parts|
      op = parts.first
      content = op.fetch("insert")
      next "[Image: #{content.dig("questionImage", "alt")}]" if content.is_a?(Hash)
      link = op.dig("attributes", "link")
      next content unless link

      label = parts.pluck("insert").join
      label == link ? label : "#{label} (#{link})"
    end.join.strip.presence
  end

  private

  def validate_image(op)
    image = op["insert"]
    if image.is_a?(Hash) && image.keys == ["questionImage"] && op.keys == ["insert"]
      value = image["questionImage"]
      return if value.is_a?(Hash) && (value.keys - %w[id alt]).empty? &&
        value["id"].is_a?(Integer) && value["id"].between?(1, 2**63 - 1) &&
        value["alt"].is_a?(String) && value["alt"].strip.present?
    end
    raise Invalid, "Insert an uploaded image and give it a description."
  end

  def validate_formats(attributes)
    raise Invalid, "Invalid formatting." unless attributes.is_a?(Hash)
    attributes.each do |key, value|
      case key
      when *INLINE
        next if value == true
      when "header"
        next if [1, 2, 3].include?(value)
      when "list"
        next if %w[ordered bullet].include?(value)
      when "link"
        next if self.class.http_url?(value)
        raise Invalid, "Use a link starting with https:// or http://."
      end
      raise Invalid, "Unsupported formatting."
    end
  end
end
