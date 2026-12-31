# Only the document subset of Quill Deltas is stored. Never accept client HTML or iframe sources.
class QuestionInstructions
  class Invalid < StandardError; end

  INLINE = %w[bold italic underline strike].freeze
  attr_reader :ops

  def self.for(question)
    return new(question.instructions_delta) if question.instructions_delta
    new("ops" => [ { "insert" => "#{question.description.to_s.chomp}\n" } ])
  end

  def self.from_text(text)
    normalized = text.to_s.gsub(/\r\n?/, "\n").strip
    return new("ops" => [ { "insert" => "\n" } ]) if normalized.empty?

    ops = []
    normalized.split("\n", -1).each do |line|
      line_attrs, content = extract_line_block(line)
      ops.concat(parse_inline_ops(content)) if content.present?
      newline_op = { "insert" => "\n" }
      newline_op["attributes"] = line_attrs if line_attrs.any?
      ops << newline_op
    end
    new("ops" => ops)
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

  def self.extract_line_block(line)
    case line
    when /\A(\#{1,3})\s+(.+)\z/
      [ { "header" => Regexp.last_match(1).length }, Regexp.last_match(2) ]
    when /\A[-*]\s+(.+)\z/
      [ { "list" => "bullet" }, Regexp.last_match(1) ]
    when /\A\d+\.\s+(.+)\z/
      [ { "list" => "ordered" }, Regexp.last_match(1) ]
    else
      [ {}, line ]
    end
  end

  def self.parse_inline_ops(text)
    ops = []
    pos = 0
    pattern = /\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)|(https?:\/\/[^\s<>"']+)/i

    while (match = text.match(pattern, pos))
      before = text[pos...match.begin(0)]
      ops.concat(parse_formatted_ops(before)) if before.present?

      if match[1] && match[2]
        label, url = match[1], match[2]
        if http_url?(url)
          ops.concat(parse_formatted_ops(label, { "link" => url }))
        else
          ops.concat(parse_formatted_ops(match[0]))
        end
      else
        raw_url = match[3]
        url = raw_url.sub(/[.,;:!?)\]]+\z/, "")
        suffix = raw_url.delete_prefix(url)
        if http_url?(url)
          ops << { "insert" => url, "attributes" => { "link" => url } }
          ops.concat(parse_formatted_ops(suffix)) if suffix.present?
        else
          ops.concat(parse_formatted_ops(raw_url))
        end
      end

      pos = match.end(0)
    end

    tail = text[pos..]
    ops.concat(parse_formatted_ops(tail)) if tail.present?
    ops
  end

  def self.parse_formatted_ops(text, base_attrs = {})
    ops = []
    pos = 0
    pattern = /(\*\*([^*\n]+?)\*\*|~~([^~\n]+?)~~|\*([^*\n]+?)\*)/

    while (match = text.match(pattern, pos))
      before = text[pos...match.begin(0)]
      ops << build_text_op(before, base_attrs) if before.present?

      if match[2]
        ops << build_text_op(match[2], base_attrs.merge("bold" => true))
      elsif match[3]
        ops << build_text_op(match[3], base_attrs.merge("strike" => true))
      elsif match[4]
        ops << build_text_op(match[4], base_attrs.merge("italic" => true))
      end

      pos = match.end(0)
    end

    tail = text[pos..]
    ops << build_text_op(tail, base_attrs) if tail.present?
    ops
  end

  def self.build_text_op(text, attrs)
    op = { "insert" => text }
    op["attributes"] = attrs if attrs.any?
    op
  end
  private_class_method :extract_line_block, :parse_inline_ops, :parse_formatted_ops, :build_text_op

  def initialize(delta)
    raise Invalid, "Invalid instructions." unless delta.is_a?(Hash) && delta["ops"].is_a?(Array)
    @ops = delta["ops"]
    @ops.each do |op|
      raise Invalid, "Unsupported instruction content." unless op.is_a?(Hash) && (op.keys - %w[insert attributes]).empty?
      if op["insert"].is_a?(String)
        validate_formats(op.fetch("attributes", {}))
      else
        validate_embed(op)
      end
    end
  end

  def delta
    { "ops" => ops }
  end

  def image_ids
    ops.filter_map { |op| op.dig("insert", "questionImage", "id") unless op["insert"].is_a?(String) }.uniq
  end

  def audio_ids
    ops.filter_map { |op| op.dig("insert", "questionAudio", "id") unless op["insert"].is_a?(String) }.uniq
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
      if content.is_a?(Hash)
        next "[Image: #{content.dig("questionImage", "alt")}]" if content.key?("questionImage")
        title = content.dig("questionAudio", "title").to_s.strip
        next(title.present? ? "[Audio: #{title}]" : "[Audio]") if content.key?("questionAudio")
      end
      link = op.dig("attributes", "link")
      next content unless link

      label = parts.pluck("insert").join
      label == link ? label : "#{label} (#{link})"
    end.join.strip.presence
  end

  private

  def validate_embed(op)
    insert = op["insert"]
    if insert.is_a?(Hash) && op.keys == [ "insert" ]
      if insert.keys == [ "questionImage" ]
        value = insert["questionImage"]
        return if value.is_a?(Hash) && (value.keys - %w[id alt]).empty? &&
          value["id"].is_a?(Integer) && value["id"].between?(1, 2**63 - 1) &&
          value["alt"].is_a?(String) && value["alt"].strip.present?
        raise Invalid, "Insert an uploaded image and give it a description."
      elsif insert.keys == [ "questionAudio" ]
        value = insert["questionAudio"]
        return if value.is_a?(Hash) && (value.keys - %w[id title]).empty? &&
          value["id"].is_a?(Integer) && value["id"].between?(1, 2**63 - 1) &&
          (value["title"].nil? || value["title"].is_a?(String))
        raise Invalid, "Insert an uploaded or recorded audio clip."
      end
    end
    raise Invalid, "Unsupported instruction content."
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
