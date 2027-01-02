require "application_system_test_case"

class QuestionInstructionsSystemTest < ApplicationSystemTestCase
  include Warden::Test::Helpers

  def after_teardown
    page.driver.quit
    super
  end

  teardown do
    Warden.test_reset!
  end

  test "master author formats instructions, uploads an image and reopens the saved document" do
    login_as users(:master_admin), scope: :user
    category = QuestionCategory.create!(name: "Parent empathy", duration_days: 28)
    visit new_admin_question_category_question_path(category)
    assert_selector ".ql-editor"
    fill_in "question_title", with: "Empathy"
    select "Short Answer", from: "question_question_type"
    find(".ql-editor").click
    find("button.ql-bold").click
    find(".ql-editor").send_keys("Be kind")
    find("button.ql-bold").click
    find(".ql-editor").send_keys(:enter)
    click_button "Insert link or YouTube video", match: :first
    fill_in "instruction-detail", with: "https://youtu.be/abcdefghijk?t=28"
    click_button "Insert", exact: true
    find(".instruction-editor input[data-instruction-editor-target='file']", visible: :all).attach_file(Rails.root.join("public/icon.png"))
    fill_in "instruction-detail", with: "Learning illustration"
    click_button "Insert", exact: true
    assert_selector ".ql-editor img[alt='Learning illustration'][src]"
    click_button "Participant preview"
    assert_selector ".question-instructions iframe[src*='start=28']"
    assert_selector ".question-instructions strong", text: "Be kind"
    assert_selector ".question-instructions img[alt='Learning illustration']"
    click_button "Back to editor"
    click_button "Create Question"
    assert_current_path builder_admin_question_category_path(category)
    visit edit_admin_question_category_question_path(category, category.questions.find_by!(title: "Empathy"))
    assert_selector ".ql-editor strong", text: "Be kind"
    assert_selector ".ql-editor img[alt='Learning illustration'][src]"
    assert_selector ".ql-editor a[href*='youtu.be']"
    assert_selector ".ql-editor img" do |img|
      img.evaluate_script("this.naturalWidth > 0")
    end
    click_button "Participant preview"
    assert_selector ".question-instructions img[alt='Learning illustration']"
    assert_selector ".question-instructions img" do |img|
      img.evaluate_script("this.naturalWidth > 0")
    end
  end

  test "a participant sees a responsive player and can answer each question type" do
    student = participants(:two)
    institute = institutes(:two)
    institute.update_columns(active: true)
    login_as users(:two), scope: :user
    assignment = institute.assignments.create!(title: "Video activity", start_date: Date.current, end_date: Date.current + 2,
      assignment_type: "individual", participant: student, active: true)
    assignment.assignment_participants.create!(participant: student)
    Question.question_types.keys.each_with_index do |type, index|
      question = institute.questions.new(title: type.humanize, question_type: type, description: "https://youtu.be/abcdefghijk?t=5")
      if question.requires_options?
        question.options.build(text: "Yes", value: "Yes")
        question.options.build(text: "No", value: "No")
      end
      question.save!
      assignment.assignment_questions.create!(question: question, order_number: index + 1)
    end
    [390, 1280].each do |width|
      page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride", width: width, height: 850, deviceScaleFactor: 1, mobile: width < 500)
      visit take_assignment_participant_portal_assignment_path(assignment)
      assert_in_delta width, page.evaluate_script("window.innerWidth"), 1
      assert_selector ".question-item .question-instructions iframe", count: Question.question_types.size
      all(".question-item").each do |item|
        # Rating questions use visually hidden inputs with clickable star labels.
        assert item.has_css?("input[name^='responses'], textarea, select", visible: :all), item.text
        assert item.has_css?(".question-instructions a", text: "Open on YouTube")
      end
      assert_no_selector "label iframe"
      frame = find(".instruction-video iframe", match: :first)
      dimensions = frame.evaluate_script("[this.clientWidth, this.clientHeight]")
      assert_operator dimensions.first, :<=, width
      assert_operator dimensions.first, :>, width < 500 ? 200 : 450
      assert_in_delta 16.0 / 9, dimensions.first.fdiv(dimensions.last), 0.05
      field = first(".question-item input[type=text]")
      field.set("My answer")
      assert_equal "My answer", field.value
    end
  end

  test "institute admin uses the toolbar on a phone and can continue after validation" do
    login_as users(:one), scope: :user
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride", width: 390, height: 844, deviceScaleFactor: 1, mobile: true)
    visit new_institute_admin_question_path
    assert_selector ".ql-editor"
    fill_in "question_title", with: "Daily notes"
    select "Short Answer", from: "question_question_type"
    find(".ql-editor").click
    find("button.ql-underline").click
    find(".ql-editor").send_keys("Respond today")
    fill_in "question_to_day", with: "1"
    fill_in "question_from_day", with: "2"
    click_button "Create Question"
    assert_selector ".alert-danger"
    assert_selector ".ql-editor u", text: "Respond today"
    fill_in "question_to_day", with: "2"
    click_button "Create Question"
    assert_selector ".question-instructions u", text: "Respond today"
  end

  test "author uploads audio, previews it, saves and reopens the question" do
    login_as users(:one), scope: :user
    visit new_institute_admin_question_path
    assert_selector ".ql-editor"
    fill_in "question_title", with: "Listening test"
    select "Short Answer", from: "question_question_type"
    find(".ql-editor").click
    find(".ql-editor").send_keys("Listen to the prompt")
    find(".ql-editor").send_keys(:enter)
    find(".instruction-editor input[data-instruction-editor-target='audioFile']", visible: :all)
      .attach_file(Rails.root.join("test/fixtures/files/sample.wav"))
    assert_selector ".ql-editor audio.question-audio[src]"
    click_button "Participant preview"
    assert_selector ".question-instructions .instruction-audio audio[controls][src]"
    click_button "Back to editor"
    click_button "Create Question"
    assert_selector ".question-instructions .instruction-audio audio[controls][src]"
    question = institutes(:one).questions.find_by!(title: "Listening test")
    visit edit_institute_admin_question_path(question)
    assert_selector ".ql-editor audio.question-audio[src]"
  end
end
