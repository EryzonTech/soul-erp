require_relative "../reward_test_support"
require "application_system_test_case"
require "minitest/mock"

class ParticipantScratchCardsTest < ApplicationSystemTestCase
  include RewardTestSupport
  include Warden::Test::Helpers

  setup do
    @admin = users(:master_admin)
    @user = users(:two)
    @student = participants(:two)
    @institute = institutes(:two)
    @institute.update_columns(active: true)
    @day = Rewards::ZONE.today
    login_as @user, scope: :user
  end

  teardown do
    Warden.test_reset!
  end

  def after_teardown
    # Reset the browser by ending its session so storage and touch emulation are isolated.
    page.driver.quit
    super
  end

  test "mouse strokes clear the foil and reveal cash in place" do
    card = issue_card("money", 12_050)
    page.current_window.resize_to(1280, 900)
    open_card
    assert_selector ".scratch-dialog[open] .scratch-foil canvas"
    assert_selector "#participant-reward-nav-status .badge", text: "Card ready"

    stroke(:mouse, [ [ 0.15, 0.18 ], [ 0.43, 0.18 ] ])
    short_progress = scratch_progress
    assert_operator short_progress, :>, 0
    assert_operator short_progress, :<, 35
    assert_selector ".scratch-flecks span[style]", visible: :all
    3.times { stroke(:mouse, [ [ 0.15, 0.18 ], [ 0.43, 0.18 ] ]) }
    assert_in_delta short_progress, scratch_progress, 1
    assert_nil card.reload.scratched_at

    finish_scratch(:mouse)
    assert_selector ".scratch-dialog[open] [data-fresh-reveal][data-outcome='money']", text: "₹120.50 cash"
    assert_current_path participant_portal_rewards_path
    assert_selector ".scratch-balance-cash dd", text: "₹120.50"
    assert_selector ".scratch-history[data-currency='money'] .scratch-history-list", text: "Scratch card reward"
    assert_no_selector "#participant-reward-nav-status .badge"
    assert_equal 1, card.wallet.ledger_entries.count

    find(".scratch-dialog-close").click
    assert_no_selector "dialog[open]"
    assert_selector ".scratch-ticket[data-status='scratched'] h3:focus"
    assert_selector ".scratch-balance-cash.is-updated"
    assert_no_selector ".scratch-balance-coins.is-updated"
  end

  test "touch strokes open the mobile sheet and reveal coins" do
    card = issue_card("coins", 25)
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride", width: 400, height: 850, deviceScaleFactor: 1, mobile: true)
    visit participant_portal_rewards_path
    click_link "Scratch a card"
    assert_selector ".scratch-dialog[open]" do |dialog|
      page.evaluate_script("Math.abs(innerHeight - arguments[0].getBoundingClientRect().bottom) <= 1", dialog)
    end
    assert_equal "none", page.evaluate_script("getComputedStyle(document.querySelector('.scratch-foil canvas')).touchAction")

    stroke(:touch, [ [ 0.15, 0.18 ], [ 0.8, 0.18 ] ])
    assert_operator scratch_progress, :>, 0
    assert_nil card.reload.scratched_at
    finish_scratch(:touch)

    assert_selector ".scratch-dialog[open] [data-outcome='coins']", text: "25 coins"
    assert_equal "scratch-coin-flutter", page.evaluate_script("getComputedStyle(document.querySelector('.scratch-confetti span')).animationName")
    assert_selector ".scratch-balance-coins dd", text: "25"
    assert_selector ".scratch-history[data-currency='coins'] .scratch-history-list", text: "Scratch card reward"
    assert_equal [ 0, 25, 0 ], card.wallet.balance_snapshot
    find(".scratch-dialog-close").click
    assert_selector ".scratch-balance-coins.is-updated"
    assert_selector ".scratch-hero-link:focus", text: "How to earn"
  end

  test "the keyboard reveal can retry a failed request and Better Luck creates no credit" do
    card = issue_card("better_luck", 0)
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [ { name: "prefers-reduced-motion", value: "reduce" } ])
    visit participant_portal_rewards_path
    opener = find_button("Scratch card", exact: true)
    opener.send_keys(:enter)
    assert_selector "dialog[open]"
    assert_equal "none", page.evaluate_script("getComputedStyle(document.querySelector('dialog')).animationName")
    find(".scratch-dialog-close").send_keys(:escape)
    assert_no_selector "dialog[open]"
    assert_selector ".scratch-card-open:focus"
    opener.send_keys(:enter)

    # Chrome blocks port 1 before a request is sent.
    page.execute_script(<<~JS)
      document.querySelector('dialog form').addEventListener('turbo:before-fetch-request', (event) => {
        event.detail.url.port = '1'
      }, { once: true })
    JS
    find_button("Reveal without scratching").send_keys(:enter)
    assert_selector ".scratch-reveal-status", text: "Try again."
    assert_nil card.reload.scratched_at

    page.execute_script(<<~JS)
      document.querySelector('dialog form').addEventListener('turbo:before-fetch-request', (event) => {
        event.preventDefault()
        window.resumeScratchReveal = event.detail.resume
      }, { once: true })
    JS
    find_button("Reveal without scratching").send_keys(:enter)
    assert_selector ".scratch-dialog.is-revealing .scratch-reveal-status", text: "Revealing your reward"
    assert_selector "dialog[open]" do
      page.evaluate_script("typeof window.resumeScratchReveal === 'function'")
    end
    assert_nil card.reload.scratched_at
    page.execute_script("window.resumeScratchReveal()")
    assert_selector ".scratch-dialog[open] [data-outcome='better_luck']", text: "Better Luck Next Time"
    assert_equal "none", page.evaluate_script("getComputedStyle(document.querySelector('#scratch-dialog-result .scratch-result')).animationName")
    assert_no_selector ".scratch-dialog .scratch-confetti"
    assert_equal 0, card.wallet.ledger_entries.count
    assert card.reload.scratched_at?
  end

  test "submitting an eligible assignment opens its card on the participant home page" do
    assignment_path, question, campaign = assignment_reward
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride", width: 390, height: 844, deviceScaleFactor: 1, mobile: true)
    visit assignment_path
    fill_in "responses[#{question.id}][answer]", with: "Done"
    click_button "Submit Assignment"

    assert_selector ".scratch-dialog[open] h2", text: "Browser test card"
    home_path = participant_portal_root_path(date: @day)
    assert_current_path home_path
    assert_selector "#participant-dashboard-heading"
    assert_no_selector ".reward-earned-notice"
    assert_nil Rewards::Card.find_by!(campaign: campaign).scratched_at
    within(".scratch-dialog") { click_button "Reveal without scratching" }
    assert_selector ".scratch-dialog[open] [data-outcome='coins']", text: "25 coins"
    find("button[aria-label='Close scratch card']").click
    assert_no_selector "dialog[open]"
    assert_current_path home_path
    assert_selector "#participant-dashboard-heading:focus"
    assert_no_button "Submit Assignment"
    assert_predicate Rewards::Card.find_by!(campaign: campaign), :scratched_at?
    visit home_path
    assert_no_selector "dialog[open]"
  end

  test "a queued assignment reward opens when issued and can be closed for later" do
    assignment_path, question, campaign = assignment_reward
    visit assignment_path
    fill_in "responses[#{question.id}][answer]", with: "Done"
    issuer = Rewards::IssueCards.new(@student.id)

    issuer.stub(:call, ->(**) { raise ActiveRecord::LockWaitTimeout }) do
      Rewards::IssueCards.stub(:new, issuer) do
        click_button "Submit Assignment"
        assert_selector "[data-controller='assignment-reward']", visible: :all
        assert_no_selector "dialog[open]"
      end
    end

    RewardEventJob.perform_now(@student.id)
    assert_selector ".scratch-dialog[open] h2", text: "Browser test card"
    find("button[aria-label='Close scratch card']").click
    assert_no_selector "dialog[open]"
    assert_current_path participant_portal_root_path(date: @day)
    visit participant_portal_rewards_path
    assert_selector ".scratch-ticket[data-status='available']"
    assert_nil Rewards::Card.find_by!(campaign: campaign).scratched_at
  end

  test "an open portal receives an attendance reward and opens it only on request" do
    campaign = publish_campaign("coins", 25, triggers: { "attendance" => { "limit" => "day" } })
    program = training_programs(:two)
    program.update_columns(start_date: @day - 1, end_date: @day + 1, participant_id: @student.id, program_type: "individual")
    visit participant_portal_rewards_path

    assert_selector "[data-controller='reward-availability']", visible: :all, wait: 8 do |element|
      page.evaluate_script("window.Stimulus?.getControllerForElementAndIdentifier(arguments[0], 'reward-availability')?.pollTimer === null", element)
    end
    assert_no_selector ".reward-earned-notice"
    assert_selector ".scratch-empty", text: "No scratch cards yet"
    click_link "How to earn"
    assert_selector ".scratch-earning-rules[open] li", text: "Present or late attendance"
    program.attendances.create!(participant: @student, date: @day, status: "present", marked_by: @admin)
    RewardEventJob.perform_now(@student.id)

    assert_selector ".reward-earned-notice", text: "You earned a scratch card!"
    assert_equal "reward-ticket-flip", page.evaluate_script("getComputedStyle(document.querySelector('.reward-earned-icon')).animationName")
    assert_selector ".scratch-ticket[data-status='available']"
    assert_no_selector "dialog[open]"
    click_link "Scratch now"
    assert_selector ".scratch-dialog[open] h2", text: "Browser test card"
    assert_nil Rewards::Card.find_by!(campaign: campaign).scratched_at
  end

  private

  def assignment_reward
    question = @institute.questions.create!(title: "How did it go?", question_type: "short_answer", required: true, active: true)
    assignment = @institute.assignments.create!(title: "Daily check-in", start_date: @day - 1, end_date: @day + 1,
      assignment_type: "individual", active: true)
    assignment.assignment_participants.create!(participant: @student)
    assignment.assignment_questions.create!(question: question, order_number: 1)
    campaign = publish_campaign("coins", 25, triggers: { "assignment_submit" => { "limit" => "day" } }, assignment_ids: [ assignment.id ])
    [ take_assignment_participant_portal_assignment_path(assignment, date: @day), question, campaign ]
  end

  def issue_card(kind, amount)
    campaign = publish_campaign(kind, amount, triggers: { "first_login" => { "limit" => "day" } })
    Rewards::CaptureEvent.login(@user)
    RewardEventJob.perform_now(@student.id)
    Rewards::Card.find_by!(campaign: campaign)
  end

  def publish_campaign(kind, amount, triggers:, assignment_ids: [])
    model = cash_model(@admin)
    assignment_ids = [ reward_assignment(@student, @day).id ] if assignment_ids.empty?
    campaign = Rewards::Campaign.new
    campaign.save_version!({ name: "Browser test card", status: "active", description: "", rules: "", starts_on: @day, ends_on: @day + 1,
      institute_ids: [ @institute.id ], assignment_ids: assignment_ids, model_version_id: model.id, triggers: triggers }, actor: @admin)
    set_reserved_prize(campaign, @student, kind, amount)
    campaign
  end

  def open_card
    visit participant_portal_rewards_path
    click_button "Scratch card", exact: true
  end

  def finish_scratch(kind)
    stroke(kind, [ [ 0.12, 0.3 ], [ 0.9, 0.3 ], [ 0.9, 0.52 ], [ 0.12, 0.52 ], [ 0.12, 0.75 ], [ 0.9, 0.75 ] ])
  end

  def scratch_progress
    find(".scratch-progress").value.to_f
  end

  def stroke(kind, fractions)
    canvas = find(".scratch-foil canvas")
    left, top, width, height = page.evaluate_script("(({left, top, width, height}) => [left, top, width, height])(arguments[0].getBoundingClientRect())", canvas)
    actions = page.driver.browser.action
    pointer = actions.add_pointer_input(kind, "scratch-#{kind}")
    fractions.each_with_index do |(x, y), index|
      pointer.create_pointer_move(x: (left + width * x).round, y: (top + height * y).round, duration: 0.10, origin: :viewport)
      pointer.create_pointer_down(:left) if index.zero?
    end
    pointer.create_pointer_up(:left)
    actions.perform
  end
end
