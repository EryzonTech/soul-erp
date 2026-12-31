require "test_helper"

class QuestionInstructionsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @admin = users(:master_admin)
    @category = QuestionCategory.create!(name: "Instructions", duration_days: 28)
    @institute = institutes(:two)
    sign_in @admin
  end

  def upload
    post admin_instruction_images_path, params: {
      file: Rack::Test::UploadedFile.new(Rails.root.join("public/icon.png"), "image/png")
    }
    assert_response :created, response.body.truncate(200)
    response.parsed_body.fetch("id")
  end

  def document(id)
    { ops: [
      { insert: "Read carefully", attributes: { bold: true, italic: true, underline: true } },
      { insert: "\n" },
      { insert: "Watch this", attributes: { link: "https://youtu.be/abcdefghijk?t=1m5s" } },
      { insert: "\n" },
      { insert: { questionImage: { id: id, alt: "Day one instructions" } } },
      { insert: "\n" }
    ] }.to_json
  end

  def create_master(id)
    post admin_question_category_questions_path(@category), params: {
      question: { title: "Reflect", question_type: "short_answer", instructions_json: document(id) }
    }
    assert_response :redirect, response.body.truncate(240)
    @category.questions.last
  end

  test "master preview, save, duplicate and institute import retain authorized images and plain text" do
    id = upload
    get admin_instruction_image_path(id)
    assert_response :success
    assert_equal "image/png", response.media_type
    post preview_admin_instruction_images_path, params: { instructions_json: document(id) }
    assert_response :success
    assert_select "u em strong", text: "Read carefully"
    assert_select "img[alt='Day one instructions']"
    assert_select "iframe[src='https://www.youtube-nocookie.com/embed/abcdefghijk?start=65']"
    assert_select "a", text: "Open on YouTube"

    question = create_master(id)
    assert_includes question.description, "Watch this (https://youtu.be/abcdefghijk?t=1m5s)"
    assert_includes question.description, "[Image: Day one instructions]"
    assert_equal [id], question.instruction_images.blobs.ids
    post duplicate_admin_question_category_question_path(@category, question)
    assert_response :redirect
    assert_equal [id], @category.questions.find_by!(title: "Copy of Reflect").instruction_images.blobs.ids
    copy = question.deep_clone_for_institute(@institute)
    patch admin_question_category_question_path(@category, question), params: {
      question: { instructions_json: { ops: [ { insert: "Replacement\n" } ] }.to_json }
    }
    assert_response :redirect
    assert_empty question.reload.instruction_images
    assert_equal [id], copy.reload.instruction_images.blobs.ids
    assert_equal "Replacement", question.description
    assert_equal "Reflect", copy.title
  end

  test "legacy text is escaped, bare videos are embedded and unrelated links remain clickable" do
    sign_in users(:one)
    question = institutes(:one).questions.create!(title: "Legacy", description: <<~TEXT)
      <script>alert(1)</script>
      https://www.youtube.com/watch?v=abcdefghijk&t=42s
      https://youtube.com/shorts/ZYXabcdefgh https://www.youtube.com/embed/12345678901
      https://example.com/watch?v=abcdefghijk https://www.youtube.com/watch?v=bad
    TEXT
    get institute_admin_question_path(question)
    assert_response :success
    assert_select ".question-instructions script", count: 0
    assert_select ".question-instructions iframe", count: 3
    assert_select "iframe[src='https://www.youtube-nocookie.com/embed/abcdefghijk?start=42']"
    assert_select ".question-instructions a[href='https://example.com/watch?v=abcdefghijk']"
    assert_nil question.reload.instructions_delta
  end

  test "the institute editor can copy a master, duplicate it and remove media independently" do
    id = upload
    master = create_master(id)
    sign_in users(:one)
    get edit_institute_admin_question_path(master)
    assert_response :success
    assert_select "[data-controller='instruction-editor']"
    patch institute_admin_question_path(master), params: {
      question: { title: "Our copy", instructions_json: document(id) }
    }
    assert_response :redirect
    copy = institutes(:one).questions.find_by!(title: "Our copy")
    assert_equal [id], copy.instruction_images.blobs.ids
    get institute_admin_instruction_image_path(id, question_id: copy.id)
    assert_response :success
    post duplicate_institute_admin_question_path(copy)
    assert_response :redirect
    duplicate = institutes(:one).questions.find_by!(title: "Copy of Our copy")
    assert_equal copy.instructions_delta, duplicate.instructions_delta
    assert_equal [id], duplicate.instruction_images.blobs.ids
    patch institute_admin_question_path(copy), params: { question: { instructions_json: '{"ops":[{"insert":"Local"}]}' } }
    assert_equal "Local", copy.reload.description
    assert_empty copy.instruction_images
    assert_equal [id], master.reload.instruction_images.blobs.ids
    assert_equal [id], duplicate.reload.instruction_images.blobs.ids
  end

  test "upload, preview and attachment scopes are isolated and abandoned media is reclaimed" do
    id = upload
    sign_in users(:one)
    get institute_admin_instruction_image_path(id)
    assert_response :not_found
    post preview_institute_admin_instruction_images_path, params: { instructions_json: document(id) }
    assert_response :unprocessable_entity
    assert_no_difference "Question.count" do
      post institute_admin_questions_path, params: { question: { title: "Invalid", question_type: "short_answer", instructions_json: document(id) } }
      assert_response :unprocessable_entity
    end
    post institute_admin_instruction_images_path, params: { file: Rack::Test::UploadedFile.new(StringIO.new("fake"), "image/png", original_filename: "fake.png") }
    assert_response :unprocessable_entity
    sign_in @admin
    kept = upload
    create_master(kept)
    travel 25.hours do
      CleanupQuestionImagesJob.perform_now
      assert_not ActiveStorage::Blob.exists?(id)
      assert ActiveStorage::Blob.exists?(kept)
    end
  end

  test "participants can see only assigned images and the same instructions after submission" do
    id = upload
    question = create_master(id).deep_clone_for_institute(@institute)
    student = participants(:two)
    sign_in users(:two)
    path = participant_portal_instruction_image_path(question, id)
    get path
    assert_response :not_found
    assignment = @institute.assignments.create!(title: "Watch", start_date: Date.current, end_date: Date.current + 2,
      assignment_type: "individual", participant: student, active: true)
    assignment.assignment_participants.create!(participant: student)
    assignment.assignment_questions.create!(question: question, order_number: 1)
    get path
    assert_response :success
    assert_equal "image/png", response.media_type
    [participant_portal_assignment_path(assignment), take_assignment_participant_portal_assignment_path(assignment)].each do |url|
      get url
      assert_response :success
      assert_select ".question-instructions iframe", count: 1
      assert_select ".question-instructions img[src=?]", path
    end
    post submit_participant_portal_assignment_path(assignment), params: { date: Date.current.to_s, responses: { question.id => { answer: "Done" } } }
    assert_response :redirect
    log = student.assignment_response_logs.find_by!(assignment: assignment)
    get participant_portal_response_path(log)
    assert_response :success
    assert_select ".question-instructions iframe", count: 1
    assert_select ".question-instructions img[src=?]", path
    sign_in users(:one)
    get institute_admin_instruction_image_path(id, question_id: question.id)
    assert_response :not_found
  end

  test "media uploads require an author and the server enforces the size limit" do
    sign_in users(:two)
    assert_no_difference "ActiveStorage::Blob.count" do
      post admin_instruction_images_path, params: { file: "no file" }
      assert_response :redirect
      post institute_admin_instruction_images_path, params: { file: "no file" }
      assert_response :redirect
      sign_in @admin
      big = Rack::Test::UploadedFile.new(StringIO.new("a" * (5.megabytes + 1)), "image/png", original_filename: "big.png")
      post admin_instruction_images_path, params: { file: big }
      assert_response :unprocessable_entity
      assert_includes response.parsed_body.fetch("error"), "5 MB"
    end
  end

  test "linked text, lists, headings and plain exports use the same content" do
    doc = { ops: [
      { insert: "Activities" }, { insert: "\n", attributes: { header: 2 } },
      { insert: "Read <notes>", attributes: { link: "https://example.com/notes" } },
      { insert: "\n", attributes: { list: "ordered" } },
      { insert: "Watch <this>", attributes: { link: "https://www.youtube.com/watch?v=abcdefghijk&list=extras" } },
      { insert: "\n", attributes: { list: "ordered" } },
      { insert: "Submit" }, { insert: "\n", attributes: { list: "bullet" } }
    ] }.to_json
    post preview_admin_instruction_images_path, params: { instructions_json: doc }
    assert_response :success
    assert_select "h5", text: "Activities"
    assert_select "ol li", count: 2
    assert_select "ul li", text: "Submit"
    assert_select "ol li a[href='https://example.com/notes']", text: "Read <notes>"
    assert_select "ol li iframe[title='Watch <this>']", count: 1
    assert_select "ol li iframe[allowfullscreen]"
    assert_select "notes, this", count: 0
    assert_includes QuestionInstructions.parse(doc).plain_text, "Read <notes> (https://example.com/notes)"
  end

  test "clearing optional instructions removes the extra space, media and rich document" do
    question = create_master(upload)
    patch admin_question_category_question_path(@category, question), params: {
      question: { instructions_json: { ops: [ { insert: "\n" } ] }.to_json }
    }
    assert_response :redirect
    assert_nil question.reload.instructions_delta
    assert_nil question.description
    assert_empty question.instruction_images
    post preview_admin_instruction_images_path, params: { instructions_json: { ops: [ { insert: "\n" } ] }.to_json }
    assert_response :success
    assert_select ".question-instructions", count: 0
  end

  test "a YouTube link across inline formats has one player and one plain export destination" do
    url = "https://youtu.be/abcdefghijk"
    json = { ops: [
      { insert: "Watch ", attributes: { link: url } },
      { insert: "this", attributes: { link: url, bold: true } },
      { insert: "\n" }
    ] }.to_json
    post preview_admin_instruction_images_path, params: { instructions_json: json }
    assert_response :success
    assert_select ".instruction-video iframe", count: 1
    assert_select ".instruction-video strong", text: "this"
    assert_select ".instruction-video iframe[title='Watch this']"
    assert_equal "Watch this (#{url})", QuestionInstructions.parse(json).plain_text
  end

  test "the participant's own question details also embed legacy YouTube links" do
    sign_in users(:two)
    question = participants(:two).custom_questions.create!(institute: @institute, title: "Practice",
      question_type: :short_answer, description: "Watch https://youtu.be/abcdefghijk")
    get participant_portal_question_path(question)
    assert_response :success
    assert_select ".question-instructions iframe", count: 1
  end

  test "unsupported embeds and dangerous links are rejected" do
    [ { insert: { video: "https://example.com" } }, { insert: { image: "data:image/svg+xml,abc" } },
      { insert: "test", attributes: { link: "javascript:alert(1)" } },
      { insert: "test", attributes: { onclick: "alert(1)" } } ].each do |op|
      post preview_admin_instruction_images_path, params: { instructions_json: { ops: [op] }.to_json }
      assert_response :unprocessable_entity
    end
  end

  test "audio upload, preview, range streaming, isolation and cleanup work end to end" do
    post admin_instruction_audios_path, params: {
      file: Rack::Test::UploadedFile.new(Rails.root.join("test/fixtures/files/sample.wav"), "audio/wav")
    }
    assert_response :created, response.body.truncate(200)
    audio_id = response.parsed_body.fetch("id")

    get admin_instruction_audio_path(audio_id)
    assert_response :success
    assert_equal "bytes", response.headers["Accept-Ranges"]

    get admin_instruction_audio_path(audio_id), headers: { "Range" => "bytes=0-15" }
    assert_response :partial_content
    assert_equal "bytes 0-15/48", response.headers["Content-Range"]
    assert_equal 16, response.body.bytesize

    audio_doc = { ops: [
      { insert: "Listen carefully\n" },
      { insert: { questionAudio: { id: audio_id, title: "Pronunciation" } } },
      { insert: "\n" }
    ] }.to_json

    post preview_admin_instruction_images_path, params: { instructions_json: audio_doc }
    assert_response :success
    assert_select ".instruction-audio audio[controls]"

    post admin_question_category_questions_path(@category), params: {
      question: { title: "Listen", question_type: "short_answer", instructions_json: audio_doc }
    }
    assert_response :redirect
    question = @category.questions.find_by!(title: "Listen")
    assert_equal [ audio_id ], question.instruction_audios.blobs.ids
    assert_includes question.description, "[Audio: Pronunciation]"

    # Other institute admin cannot access unattached/foreign audio
    sign_in users(:one)
    get institute_admin_instruction_audio_path(audio_id)
    assert_response :not_found

    # Assigned participant can stream audio with Range support
    student = participants(:two)
    institute = institutes(:two)
    institute.update_columns(active: true)
    assignment = institute.assignments.create!(title: "Audio activity", start_date: Date.current, end_date: Date.current + 2,
      assignment_type: "individual", participant: student, active: true)
    assignment.assignment_participants.create!(participant: student)
    assignment.assignment_questions.create!(question: question, order_number: 1)

    sign_in users(:two)
    get participant_portal_instruction_audio_path(question, audio_id), headers: { "Range" => "bytes=0-9" }
    assert_response :partial_content
    assert_equal 10, response.body.bytesize
  end

  test "invalid audio upload is rejected" do
    post admin_instruction_audios_path, params: {
      file: Rack::Test::UploadedFile.new(Rails.root.join("public/icon.png"), "image/png")
    }
    assert_response :unprocessable_entity
    assert_match(/MP3, WAV, OGG, M4A or WebM/, response.parsed_body["error"])
  end

  test "QuestionInstructions.from_text converts links, headings, lists and inline formats safely" do
    text = <<~TEXT
      ## Daily Steps
      - Read [**Guide**](https://example.com/guide)
      - Watch https://youtu.be/abcdefghijk.
      1. *Reflect* and ~~skip~~ [bad](javascript:alert(1))
    TEXT

    doc = QuestionInstructions.from_text(text)
    assert_includes doc.delta["ops"], { "insert" => "\n", "attributes" => { "header" => 2 } }
    assert_includes doc.delta["ops"], { "insert" => "Guide", "attributes" => { "link" => "https://example.com/guide", "bold" => true } }
    assert_includes doc.delta["ops"], { "insert" => "https://youtu.be/abcdefghijk", "attributes" => { "link" => "https://youtu.be/abcdefghijk" } }
    assert_includes doc.delta["ops"], { "insert" => "Reflect", "attributes" => { "italic" => true } }
    assert_includes doc.delta["ops"], { "insert" => "skip", "attributes" => { "strike" => true } }
    assert doc.delta["ops"].none? { |op| op.dig("attributes", "link").to_s.start_with?("javascript:") }
  end
end
