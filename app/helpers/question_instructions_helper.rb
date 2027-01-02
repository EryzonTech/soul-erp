module QuestionInstructionsHelper
  def question_instructions(question, portal: :participant_portal)
    return if question.description.blank? && question.instructions_delta.blank?

    render_instructions(QuestionInstructions.for(question), question.id, portal)
  end

  def render_instructions(document, question_id, portal)
    return "".html_safe if document.empty?

    blocks = []
    line = []
    list = []
    list_type = nil
    flush_list = lambda do
      blocks << content_tag(list_type, safe_join(list)) if list.any?
      list.clear
    end

    document.runs.each do |parts|
      op = parts.first
      if parts.size > 1
        text = parts.pluck("insert").join
        label = safe_join(parts.map { |part| apply_inline_formats(part["insert"], part["attributes"]) })
        line << instruction_link(text, op.dig("attributes", "link"), label)
        next
      end
      attributes = op.fetch("attributes", {})
      insert = op["insert"]
      if insert.is_a?(Hash)
        if insert.key?("questionImage")
          image = insert.fetch("questionImage")
          line << tag.img(src: instruction_image_url_for(portal, question_id, image["id"]),
            alt: image["alt"], loading: "lazy")
        elsif insert.key?("questionAudio")
          audio = insert.fetch("questionAudio")
          player = tag.audio(
            controls: true,
            preload: "metadata",
            src: instruction_audio_url_for(portal, question_id, audio["id"]),
            aria: { label: audio["title"].presence || "Audio instruction" }
          )
          line << tag.div(player, class: "instruction-audio")
        end
        next
      end

      insert.each_line do |chunk|
        line << formatted_instruction(chunk.chomp("\n"), attributes) unless chunk == "\n"
        next unless chunk.end_with?("\n")

        type = { "ordered" => :ol, "bullet" => :ul }[attributes["list"]]
        flush_list.call if type != list_type
        list_type = type
        content = line.empty? ? tag.br : safe_join(line)
        if type
          list << tag.li(content)
        else
          heading = { 1 => :h4, 2 => :h5, 3 => :h6 }[attributes["header"]]
          blocks << content_tag(heading || :div, content)
        end
        line.clear
      end
    end
    flush_list.call
    blocks << tag.div(safe_join(line)) if line.any?
    tag.div(safe_join(blocks), class: "question-instructions")
  end

  def instruction_image_url_for(portal, question_id, id)
    if portal == :participant_portal
      participant_portal_instruction_image_path(question_id, id)
    else
      public_send("#{portal}_instruction_image_path", id, question_id: question_id)
    end
  end

  def instruction_audio_url_for(portal, question_id, id)
    if portal == :participant_portal
      participant_portal_instruction_audio_path(question_id, id)
    else
      public_send("#{portal}_instruction_audio_path", id, question_id: question_id)
    end
  end

  private

  def formatted_instruction(text, attributes)
    inner = if attributes["link"]
      instruction_link(text, attributes["link"])
    else
      # Match bare links in historical text and in unformatted pasted content.
      safe_join(text.split(%r{(https?://[^\s<>"']+)}i).map do |part|
        url = part.sub(/[.,;:!?)\]]+\z/, "")
        if QuestionInstructions.http_url?(url)
          safe_join([ instruction_link(url, url), part.delete_prefix(url) ])
        else
          part
        end
      end)
    end
    apply_inline_formats(inner, attributes)
  end

  def apply_inline_formats(inner, attributes)
    { "bold" => :strong, "italic" => :em, "underline" => :u, "strike" => :s }.each do |key, element|
      inner = content_tag(element, inner) if attributes[key]
    end
    inner
  end

  def instruction_link(text, url, label = text)
    return ERB::Util.html_escape(text) unless QuestionInstructions.http_url?(url)
    link = { target: "_blank", rel: "noopener noreferrer" }
    source = YoutubeVideo.embed_url(url)
    return link_to(label, url, link) unless source

    player = tag.iframe(src: source, title: text == url ? "YouTube video" : text, loading: "lazy",
      allow: "encrypted-media; picture-in-picture; fullscreen", allowfullscreen: true,
      referrerpolicy: "strict-origin-when-cross-origin")
    tag.span(class: "instruction-video") do
      safe_join([ player, (tag.span(label, class: "d-block") unless text == url),
        link_to("Open on YouTube", url, link.merge(class: "small")) ].compact)
    end
  end
end
