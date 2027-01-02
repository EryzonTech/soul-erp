require_relative "../reward_test_support"
require "application_system_test_case"

class AdminScratchAndWinTest < ApplicationSystemTestCase
  include RewardTestSupport
  include Warden::Test::Helpers

  setup do
    login_as users(:master_admin), scope: :user
  end

  teardown do
    Warden.test_reset!
  end

  def after_teardown
    page.driver.quit
    super
  end

  test "the local login clock stores midnight and noon and restores afternoon times on mobile" do
    page.current_window.resize_to(390, 840)
    visit new_admin_rewards_campaign_path
    fill_in "Campaign name", with: "Clock campaign"
    select Rewards::CampaignVersion::TRIGGERS.fetch("timed_login"), from: "Add another trigger"
    assert_selector ".reward-login-clock"
    select "12", from: "reward-clock-hour"
    select "00", from: "reward-clock-minute"
    assert_field "reward-login-time", with: "00:00", visible: :all
    click_button "PM", exact: true
    assert_field "reward-login-time", with: "12:00", visible: :all
    find("button[aria-label='Increase hour']").click
    select "31", from: "reward-clock-minute"
    assert_field "reward-login-time", with: "13:31", visible: :all
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
    click_button "Save draft"
    assert_current_path admin_rewards_root_path
    campaign = Rewards::Campaign.find_by!(name: "Clock campaign")
    assert_equal "13:31", campaign.current_version.triggers.dig("timed_login", "time")
    visit edit_admin_rewards_campaign_path(campaign)
    assert_field "reward-clock-hour", with: "01"
    assert_field "reward-clock-minute", with: "31"
    assert_selector "button[aria-pressed=true]", text: "PM"
    click_button "AM", exact: true
    assert_field "reward-login-time", with: "01:31", visible: :all
  end

  test "campaign setup separates draft and activation and keeps advanced settings available" do
    visit new_admin_rewards_campaign_path
    assert_selector "h2", text: "Who can earn"
    assert_selector "h2", text: "When and how they earn"
    assert_selector "h2", text: "What they can win"
    assert_selector "details:not([open]) summary", text: "Advanced settings"
    find("summary", text: "Advanced settings").click
    assert_field "Reveal deadline"

    fill_in "Campaign name", with: "New browser campaign"
    click_button "Activate campaign"
    assert_selector ".reward-field-errors", text: /must include at least one institute/i
    assert_field "Campaign name", with: "New browser campaign"
    click_button "Save draft"
    assert_current_path admin_rewards_root_path
    assert_selector "tr", text: /New browser campaign.*Draft/m
  end

  test "campaign editor adds and removes earning activities and checks eligibility on mobile" do
    page.current_window.resize_to(420, 850)
    visit new_admin_rewards_campaign_path
    fill_in "Campaign name", with: "Calendar browser campaign"

    assert_selector "#reward-settings-first_login"
    select "Present or late attendance", from: "Add another trigger"
    within("#reward-settings-attendance") { select "Once per campaign", from: "How often" }
    within("#reward-settings-first_login") { click_button "Remove" }
    assert_no_selector "#reward-settings-first_login"

    find("summary", text: "Advanced settings").click
    assert_no_field "Add calendar override"
    find("summary", text: "Who is eligible?").click
    assert_text "Each person counts once"
    click_button "Save draft"
    assert_current_path admin_rewards_root_path

    campaign = Rewards::Campaign.find_by!(name: "Calendar browser campaign")
    assert_equal [ "attendance" ], campaign.current_version.triggers.keys
    click_link campaign.name
    within("#reward-settings-attendance") { assert_field "How often", with: "campaign" }
    find("summary", text: "Advanced settings").click
  end

  test "clearing an automatic or fixed budget leaves it blank until blur and the final row reconciles" do
    institute = institutes(:two)
    institute.update_columns(active: true)
    day = Rewards::ZONE.today
    assignment = reward_assignment(participants(:two), day)
    model = cash_model(users(:master_admin), name: "Fourteen days", budget: 967)
    visit new_admin_rewards_campaign_path
    check institute.name
    check assignment.title
    fill_in "First day to earn", with: day
    fill_in "Last day to earn", with: day + 13
    select "Fourteen days · version #{model.id}", from: "Reward model"
    check "Set a model and budget for each day"
    assert_selector ".reward-daily-preview tbody tr", count: 14
    assert_selector ".reward-daily-preview tfoot th", text: "Total budget"
    assert_selector ".reward-daily-preview tfoot td", text: "₹967"

    field = find_field("reward_campaign_daily_budgets_14")
    field.click
    field.send_keys(:end, :backspace, :backspace)
    assert page.evaluate_script("document.activeElement === arguments[0]", field)
    assert_selector "[data-rewards-budget-target=preview]:not([aria-busy=true])"
    assert_equal "", field.value
    field.send_keys("1")
    assert_field "reward_campaign_daily_budgets_13", with: "69"
    field.send_keys("00")
    next_field = find_field("reward_campaign_daily_budgets_13")
    next_field.click
    assert_field "reward_campaign_daily_budgets_12", with: "66"
    assert_equal "69", next_field.value
    next_field.send_keys(:tab)
    assert_field "reward_campaign_daily_budgets_13", with: "66"
    assert_selector ".reward-daily-preview tbody tr:last-child td:last-child", text: "₹100"
    assert_selector ".reward-daily-preview tfoot td", text: "₹967"
    assert_equal 967, all(".reward-daily-preview tbody tr td:last-child").sum { |td| td.text.delete("₹,").to_i }

    field.click
    field.send_keys(:end, :backspace, :backspace, :backspace)
    assert page.evaluate_script("document.activeElement === arguments[0]", field)
    assert_selector "[data-rewards-budget-target=preview]:not([aria-busy=true])"
    assert_equal "", field.value
    field.send_keys(:tab)
    assert_field "reward_campaign_daily_budgets_14", with: "69"
    assert_no_selector ".reward-schedule-day[data-fixed=true]"
  end

  test "model budgets automatically split on every schedule change" do
    a, b = [ 1000, 600 ].map do |amount|
      Rewards::Model.new(distribution: "budgeted").save_version!(name: "Pool #{amount}", status: "active",
        description: "", actor: users(:master_admin), budget_rupees: amount, winning_share: 10000, coin_share: 0,
        outcomes: [ { "category" => "Cash", "winner_share" => 10000, "budget_share" => 10000 } ])
    end
    visit new_admin_rewards_campaign_path
    fill_in "Campaign name", with: "Auto distribution"
    fill_in "First day to earn", with: Rewards::ZONE.today
    fill_in "Last day to earn", with: Rewards::ZONE.today + 1
    select "Pool 1000 · version #{a.id}", from: "Reward model"
    assert_field "Total cash budget (₹)", with: "1000", readonly: true
    check "Set a model and budget for each day"
    [ 1, 2 ].each { |day| assert_field "reward_campaign_daily_budgets_#{day}", with: "500", readonly: false }
    fill_in "Last day to earn", with: Rewards::ZONE.today + 2
    assert_field "reward_campaign_daily_budgets_1", with: "334"
    assert_field "schedule-model-1", with: a.id.to_s
    select "Pool 600 · version #{b.id}", from: "schedule-model-2"
    fill_in "reward_campaign_daily_budgets_2", with: "600"
    find_field("reward_campaign_daily_budgets_2").send_keys(:tab)
    assert_field "reward_campaign_daily_budgets_1", with: "200"
    assert_field "reward_campaign_daily_budgets_3", with: "200"
    assert_text "₹1,000 total"
    find("button[aria-label='Reset day 2 budget']").click
    assert_no_selector ".reward-schedule-day[data-fixed=true]"
    assert_field "reward_campaign_daily_budgets_1", with: "334"
    fill_in "reward_campaign_daily_budgets_2", with: "600"
    find_field("reward_campaign_daily_budgets_2").send_keys(:tab)
    assert_field "reward_campaign_daily_budgets_1", with: "200"
    click_button "Save draft"
    assert_current_path admin_rewards_root_path
    campaign = Rewards::Campaign.find_by!(name: "Auto distribution")
    assert_equal 1000, campaign.current_version.budget_rupees
    assert_equal({ "2" => 600 }, campaign.current_version.budget_overrides)
    page.current_window.resize_to(390, 820)
    visit edit_admin_rewards_campaign_path(campaign)
    assert_field "schedule-model-2", with: b.id.to_s
    assert_selector ".reward-schedule-day[data-fixed=true]", count: 1
    assert_selector ".reward-schedule-day[data-fixed=false]", count: 2
    assert_field "reward_campaign_daily_budgets_2", with: "600"
    assert_field "reward_campaign_daily_budgets_3", with: "200"
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
  end

  test "daily editor copies a week and keeps later changes independent" do
    Rewards::TemplateModels.install!(actor: users(:master_admin))
    base, special = %w[A G].map { |code| Rewards::Model.budgeted.find_by!(template_code: code).current_version }
    visit new_admin_rewards_campaign_path
    fill_in "Campaign name", with: "Four weeks"
    fill_in "First day to earn", with: Rewards::ZONE.today
    fill_in "Last day to earn", with: Rewards::ZONE.today + 27
    select "A · version #{base.id}", from: "Reward model"
    check "Set a model and budget for each day"
    select "G · version #{special.id}", from: "schedule-model-1"
    (1..7).each { |day| fill_in "reward_campaign_daily_budgets_#{day}", with: day * 100 }
    click_button "Copy week 1 to all weeks"
    assert_field "schedule-model-8", with: special.id.to_s
    assert_field "reward_campaign_daily_budgets_28", with: "700"
    select "A · version #{base.id}", from: "schedule-model-8"
    fill_in "reward_campaign_daily_budgets_8", with: "200"
    find_field("reward_campaign_daily_budgets_8").send_keys(:tab)
    assert_text "₹11,300 across 28 days"
    click_button "Save draft"
    assert_current_path admin_rewards_root_path
    version = Rewards::Campaign.find_by!(name: "Four weeks").current_version
    assert_equal 11300, version.budget_rupees
    assert_equal [ special.id, base.id, special.id ], [ 0, 7, 14 ].map { |offset| version.selected_model_id(version.starts_on + offset) }
  end

  test "cash model preview recalculates sample payouts and coin coverage on desktop and mobile" do
    Rewards::TemplateModels.install!(actor: users(:master_admin))
    model = Rewards::Model.budgeted.find_by!(template_code: "G")
    visit edit_admin_rewards_model_path(model)
    assert_field "Model budget (₹)", with: ""
    assert_field "Sample participants", with: "100"
    click_button "Try 200 participants"
    assert_selector "[data-budget-allocated='1000']"
    assert_selector "tr", text: /Major\s+25\s+₹180\s+20 × ₹7\s+5 × ₹8/

    page.current_window.resize_to(420, 850)
    assert_field "Cash pool (%)", with: "90"
    assert_equal "10", find_field("Coin winners (%)")[:max]
    click_button "Use remaining 10%"
    assert_field "Coin winners (%)", with: "10"
    fill_in "Coin winners (%)", with: "5"
    fill_in "Coins per winner", with: "5"
    assert_selector ".reward-budget-legend", text: /Cash winners\s*114\s*57%\s*Coin winners\s*10\s*5%\s*Better Luck\s*76\s*38%/
    assert_text "50 coins total"
    assert_text "114 of 180"
    fill_in "Model budget (₹)", with: "1237"
    assert_selector "[data-budget-allocated='1237']"
    click_button "Save model version"
    assert_current_path admin_rewards_models_path
    assert_equal 500, model.current_version.coin_share
    assert_equal 5, model.current_version.coin_amount
    assert_equal 1237, model.current_version.budget_rupees
  end

  test "cash campaign shows its live roster and blank budget before reserving the distribution" do
    institute = institutes(:two)
    institute.update_columns(active: true)
    day = Rewards::ZONE.today
    assignment = institute.assignments.create!(title: "Browser cash assignment", assignment_type: "individual",
      start_date: day, end_date: day + 7, active: true)
    assignment.assignment_participants.create!(participant: participants(:two))
    version = Rewards::Model.new(distribution: "budgeted").save_version!(name: "Browser cash model", status: "active",
      description: "", winning_share: 10_000, coin_share: 0, actor: users(:master_admin),
      outcomes: [ { "category" => "Jackpot", "winner_share" => 10_000, "budget_share" => 10_000 } ])

    visit new_admin_rewards_campaign_path
    fill_in "Campaign name", with: "Browser campaign allocation"
    check institute.name
    check assignment.title
    assert_selector "[data-rewards-budget-target='population']", text: "1"
    fill_in "First day to earn", with: day
    fill_in "Last day to earn", with: day + 2
    select "Browser cash model · version #{version.id}", from: "Reward model"
    assert_field "Total cash budget (₹)", with: ""
    fill_in "Total cash budget (₹)", with: "543"
    assert_selector "[data-budget-allocated='543']"
    click_button "Activate campaign"
    assert_current_path admin_rewards_root_path
    click_link "Browser campaign allocation"
    assert_selector "h3", text: "Reserved distribution"
    assert_selector "[data-budget-allocated='543']"
    assert_field "Total cash budget (₹)", with: "543", disabled: true
  end

  test "campaign pickers select all and group matching assignment names by institute" do
    north = institutes(:one)
    south = institutes(:two)
    north.update_columns(active: true, name: "North Campus", code: "NORTH")
    south.update_columns(active: true, name: "South Campus", code: "SOUTH")
    north_assignment = assignments(:one)
    south_assignment = assignments(:two)
    day = Rewards::ZONE.today
    [ north_assignment, south_assignment ].each do |assignment|
      assignment.update_columns(title: "Weekly check-in", start_date: day, end_date: day + 7)
    end
    completed = north.assignments.create!(title: "Completed assignment", start_date: day - 5, end_date: day - 1, assignment_type: "individual", active: true)
    shorter = north.assignments.create!(title: "Short assignment", start_date: day - 1, end_date: day, assignment_type: "individual", active: true)
    inactive = south.assignments.create!(title: "Inactive assignment", start_date: day, end_date: day + 7, assignment_type: "individual", active: false)
    north_question = questions(:required_question)
    south_question = south.questions.create!(title: "South Campus question", question_type: "paragraph", active: true)
    north_assignment.assignment_questions.create!(question: north_question)
    south_assignment.assignment_questions.create!(question: south_question)

    visit new_admin_rewards_campaign_path
    fill_in "Campaign name", with: "Campaign for both campuses"
    select "Answer a selected question", from: "Add another trigger"
    assert_field "Select all assignments", disabled: true
    assert_field "Select all questions", disabled: true
    check "Select all institutes"
    assert_checked_field north.name
    assert_checked_field south.name
    fill_in "Last day to earn", with: day + 2

    north_group = "[data-reward-options-group='#{north.id}']"
    south_group = "[data-reward-options-group='#{south.id}']"
    within(north_group) do
      assert_text "North Campus (NORTH)"
      check "Select all"
      assert_checked_field north_assignment.title
      assert_unchecked_field completed.title
      assert_unchecked_field shorter.title
    end
    within(south_group) do
      assert_text "South Campus (SOUTH)"
      assert_unchecked_field south_assignment.title
    end
    assert page.evaluate_script("arguments[0].indeterminate", find_field("Select all assignments"))

    check "Select all assignments"
    assert_field south_question.title
    assert_unchecked_field inactive.title
    assert_selector ".reward-campaign-summary", text: "Participants at North Campus and South Campus with a linked assignment can earn cards"
    select "Short Answer", from: "Question type"
    assert_no_field south_question.title
    check "Select all matching questions"
    assert_checked_field north_question.title
    select "Paragraph", from: "Question type"
    assert_unchecked_field south_question.title
    assert_no_field north_question.title
    check "Select all matching questions"
    assert_text "1 shown · 2 selected overall"
    uncheck "Select all matching questions"
    select "All question types", from: "Question type"
    assert_checked_field north_question.title
    assert_unchecked_field south_question.title
    check "Select all questions"
    assert_checked_field north_question.title
    assert_checked_field south_question.title
    uncheck "Select all questions"
    assert_unchecked_field north_question.title
    check "Select all questions"
    click_button "Save draft"
    assert_current_path admin_rewards_root_path

    campaign = Rewards::Campaign.find_by!(name: "Campaign for both campuses")
    assert_equal [ north.id, south.id ].sort, campaign.current_version.institute_ids.sort
    assert_equal [ north_assignment.id, south_assignment.id ].sort, campaign.current_version.assignment_ids.sort
    assert_equal [ north_question.id, south_question.id ].sort, campaign.current_version.triggers.dig("selected_question", "question_ids").sort

    click_link campaign.name
    assert_checked_field "Select all institutes"
    assert_checked_field "Select all assignments"
    assert_checked_field "Select all questions"
    select "Paragraph", from: "Question type"
    assert_checked_field south_question.title
    assert_no_field north_question.title
    assert_unchecked_field completed.title
    assert_unchecked_field shorter.title
    uncheck south.name
    assert_no_selector south_group
    assert_no_field south_question.title
    within(north_group) { assert_checked_field north_assignment.title }
    assert_checked_field north_question.title

    north_assignment.update_columns(start_date: day - 5, end_date: day - 1)
    visit edit_admin_rewards_campaign_path(campaign)
    assert_checked_field "Select all assignments"
    uncheck "Select all assignments"
    within(north_group) { assert_checked_field north_assignment.title }
    within(south_group) { assert_unchecked_field south_assignment.title }
  end

  test "assignments and select all are ready before the questions request finishes" do
    north = institutes(:one)
    south = institutes(:two)
    north.update_columns(active: true, name: "Northern institute")
    south.update_columns(active: true, name: "Southern institute")
    day = Rewards::ZONE.today
    north_assignment = assignments(:one)
    south_assignment = assignments(:two)
    north_assignment.update_columns(title: "Northern checklist", active: true, start_date: day, end_date: day + 7)
    south_assignment.update_columns(title: "Southern checklist", active: true, start_date: day, end_date: day + 7)
    question = south.questions.create!(title: "Southern checklist question", question_type: "short_answer", active: true)
    south_assignment.assignment_questions.create!(question: question)

    visit new_admin_rewards_campaign_path
    select "Answer a selected question", from: "Add another trigger"
    page.execute_script <<~JS
      const optionsUrl = document.querySelector("[data-rewards-options-url-value]").dataset.rewardsOptionsUrlValue;
      const originalFetch = window.fetch.bind(window);
      const optionsGate = new Promise(resolve => { window.releaseRewardOptions = resolve; });
      window.fetch = (url, options) => url === optionsUrl
        ? optionsGate.then(() => originalFetch(url, options))
        : originalFetch(url, options);
    JS

    check north.name
    check south.name
    assert_field south_assignment.title
    assert_field "Select all assignments", disabled: false
    check "Select all assignments"
    assert_checked_field north_assignment.title
    assert_checked_field south_assignment.title
    assert_no_field question.title, wait: 0
    page.execute_script("window.releaseRewardOptions()")
    assert_field question.title

    fill_in "Last day to earn", with: day + 8
    assert_field "Select all assignments", disabled: true
    assert_text "No assignments qualify for Select all with these dates."
    fill_in "Last day to earn", with: day + 7
    assert_checked_field "Select all assignments"
    uncheck "Select all assignments"
    assert_unchecked_field north_assignment.title
    assert_unchecked_field south_assignment.title
  end

  test "admin can acknowledge an overlapping campaign and activate it" do
    institute = institutes(:two)
    institute.update_columns(active: true)
    day = Rewards::ZONE.today
    admin = users(:master_admin)
    model = cash_model(admin, name: "Starter reward")
    assignment = reward_assignment(participants(:two), day)
    Rewards::Campaign.new.save_version!({ name: "Existing starter campaign", status: "active", description: "", rules: "",
      starts_on: day, ends_on: day, institute_ids: [ institute.id ], assignment_ids: [ assignment.id ], model_version_id: model.id,
      triggers: { "first_login" => { "limit" => "day" } } }, actor: admin)

    visit new_admin_rewards_campaign_path
    fill_in "Campaign name", with: "Overlapping starter campaign"
    check institute.name
    assert_selector ".reward-campaign-summary", text: "Participants at #{institute.name} can earn one card per day when they sign in for the first time that day."
    fill_in "First day to earn", with: day
    fill_in "Last day to earn", with: day
    check assignment.title
    select "Starter reward · version #{model.id}", from: "Reward model"
    click_button "Activate campaign"
    assert_selector "[role=alert] li", text: "Existing starter campaign"
    assert_not Rewards::Campaign.exists?(name: "Overlapping starter campaign")
    click_button "Save anyway"
    assert_current_path admin_rewards_root_path
    assert_selector "tr", text: /Overlapping starter campaign.*Active/m

    campaign = Rewards::Campaign.find_by!(name: "Overlapping starter campaign")
    original_version = campaign.current_version.id
    click_link campaign.name
    fill_in "Campaign name", with: "Updated starter campaign"
    click_button "Save changes"
    original_confirmation = find_button("Save anyway")[:value]

    fill_in "Campaign name", with: "Final starter campaign"
    find_field("Campaign name").send_keys(:enter)
    assert_selector "button[name=confirm_overlap]" do |button|
      button[:value] != original_confirmation
    end
    assert_equal "active", campaign.reload.status
    assert_equal original_version, campaign.current_version.id

    click_button "Save anyway"
    assert_current_path admin_rewards_root_path
    assert_equal "Final starter campaign", campaign.reload.name
    click_link campaign.name
    click_button "Pause campaign"
    assert_current_path admin_rewards_root_path
    assert_equal "inactive", campaign.reload.status
  end

  test "the payout page exposes the next action and keeps hold under more actions" do
    admin = users(:master_admin)
    participant = participants(:two)
    participant.institute.update_columns(active: true)
    day = Rewards::ZONE.today
    model = cash_model(admin)
    assignment = reward_assignment(participant, day)
    Rewards::Campaign.new.save_version!({ name: "Payout browser campaign", status: "active", description: "", rules: "", starts_on: day, ends_on: day,
      institute_ids: [ participant.institute_id ], assignment_ids: [ assignment.id ], model_version_id: model.id, triggers: { "first_login" => { "limit" => "day" } } }, actor: admin)
    event = Rewards::CaptureEvent.login(participant.user)
    RewardEventJob.perform_now(participant.id)
    card = Rewards::RevealCard.call(Rewards::Card.find_by!(event: event))

    visit admin_rewards_payouts_path
    click_button "Reserve balance"
    assert_selector "section[aria-labelledby='reward-payout-queue'] summary", text: "Record UPI transfer"
    assert_no_field "Transfer reference"
    assert_no_button "Put on hold"
    find("summary", text: "More actions").click
    click_button "Put on hold"
    assert_button "Resume payout"
    assert_no_selector "summary", text: "Record UPI transfer"
    click_button "Resume payout"
    find("summary", text: "Record UPI transfer").click
    fill_in "Transfer date", with: day
    fill_in "Transfer reference", with: "BROWSER-TRANSFER"
    click_button "Save transfer"
    within("section[aria-labelledby='reward-payout-history']") do
      assert_selector ".reward-payout-facts", text: "BROWSER-TRANSFER"
    end
    assert_no_selector "section[aria-labelledby='reward-payout-queue'] .reward-payout-card"
    assert_equal "paid", card.wallet.payouts.sole.status
    assert_equal 0, card.wallet.available_cash
  end
end
