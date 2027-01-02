require_relative "../reward_test_support"
require "test_helper"
require "minitest/mock"

class ScratchAndWinTest < ActionDispatch::IntegrationTest
  include RewardTestSupport
  include Devise::Test::IntegrationHelpers
  include ActiveJob::TestHelper

  setup do
    @admin = users(:master_admin)
    @user = users(:two)
    @student = participants(:two)
    @institute = institutes(:two)
    @institute.update_columns(active: true)
    @day = Rewards::ZONE.today
  end

  test "reward pagination keeps each list on its selected page and links back to that list" do
    triggers = { "first_login" => { "limit" => "day" } }
    cash_campaign = make_campaign(triggers: triggers)
    coins_campaign = make_campaign(triggers: triggers, kind: "coins", amount: 25)
    Rewards::CaptureEvent.login(@user)
    RewardEventJob.perform_now(@student.id)
    cash_card = Rewards::Card.find_by!(campaign: cash_campaign)
    coins_card = Rewards::Card.find_by!(campaign: coins_campaign)
    Rewards::RevealCard.call(cash_card)
    Rewards::RevealCard.call(coins_card)

    20.times do |index|
      event = cash_card.event.dup
      event.assign_attributes(first_login: false, source_key: "reward-pages-#{index}")
      event.save!
      [ cash_card, coins_card ].each do |original|
        card = original.dup
        card.assign_attributes(event: event, scratched_at: nil)
        card.save!
        Rewards::RevealCard.call(card)
      end
    end

    sign_in @user
    get participant_portal_rewards_path(money_page: 2, coins_page: 2)
    assert_response :success
    assert_select "nav[aria-label='Scratch card pages']" do
      assert_select "[aria-current='page']", text: "1"
      assert_select ".scratch-page-gap[aria-hidden='true']", count: 1
      assert_select "a[href=?]", participant_portal_rewards_path(card_page: 5, money_page: 2, coins_page: 2, anchor: "reward-card-list")
    end

    get participant_portal_rewards_path(card_page: 3, money_page: 2, coins_page: 2)
    assert_response :success
    assert_select "nav[aria-label='Scratch card pages'] li", count: 7
    assert_select "nav[aria-label='Money history pages']" do
      assert_select "[aria-current='page']", text: "2"
      assert_select "a[rel='next'][href=?]", participant_portal_rewards_path(card_page: 3, money_page: 3, coins_page: 2, anchor: "reward-money-history")
    end
    assert_select "nav[aria-label='Coin history pages']" do
      assert_select "[aria-current='page']", text: "2"
      assert_select "a[rel='prev'][href=?]", participant_portal_rewards_path(card_page: 3, money_page: 2, anchor: "reward-coins-history")
    end
  end

  test "only budgeted models are available to the admin and campaign editor" do
    sign_in @admin
    current = cash_model(@admin)
    archived = cash_model(@admin, name: "Archived reward")
    Rewards::Model.where(id: archived.model_id).update_all(distribution: "probability")
    get admin_rewards_models_path
    assert_response :success
    assert_select "a", text: current.name
    assert_select "a", text: archived.name, count: 0
    get new_admin_rewards_campaign_path
    assert_select "#reward_campaign_model_version_id option[value='#{archived.id}']", count: 0
    assert_select "#reward_campaign_model_version_id option[value='#{current.id}']", count: 1
    assert_select "details summary", text: /Who is eligible/
  end

  test "retired campaigns retain their cards and copy into a fresh draft without a model" do
    campaign = make_campaign(triggers: { "first_login" => { "limit" => "day" } })
    event = Rewards::CaptureEvent.login(@user)
    RewardEventJob.perform_now(@student.id)
    card = Rewards::Card.find_by!(event: event, campaign: campaign)
    Rewards::Model.where(id: card.model_version.model_id).update_all(distribution: "probability")
    sign_in @admin
    get admin_rewards_root_path
    assert_response :success
    assert_select ".badge", text: "Retired"
    post duplicate_admin_rewards_campaign_path(campaign)
    copy = Rewards::Campaign.order(:id).last
    assert_redirected_to edit_admin_rewards_campaign_path(copy)
    assert_nil copy.current_version.model_version_id
    assert_equal "draft", copy.status
    assert_equal "scratched", Rewards::RevealCard.call(card).status
  end

  test "coins are a share of all participants and cannot overlap the cash pool" do
    sign_in @admin
    form = { name: "Group split", status: "active", winning_share: "30", coin_share: "70", coin_amount: "5",
      budget_rupees: "1000", outcomes: { "0" => { category: "Cash", winner_share: "100", budget_share: "100" } } }
    post preview_admin_rewards_models_path(live: 1), params: { reward_model: form, sample_population: 100 }
    assert_response :success
    assert_select ".reward-budget-legend dd", text: /30\s+30%/
    assert_select ".reward-budget-legend dd", text: /70\s+70%/
    assert_select ".reward-budget-legend dd", text: /^0\s+0%/
    assert_select ".reward-budget-preview", text: /350 coins total/
    assert_no_difference "Rewards::Model.count" do
      post admin_rewards_models_path, params: { reward_model: form.merge(coin_share: "70.01") }
      assert_response :unprocessable_entity
      assert_select "input[name='reward_model[coin_share]'][max='70']"
    end
    post admin_rewards_models_path, params: { reward_model: form }
    assert_redirected_to admin_rewards_models_path
    saved = Rewards::Model.find_by!(name: "Group split").current_version
    assert saved.coin_share_of_total?
    assert_equal 7000, saved.coin_share
    get edit_admin_rewards_model_path(saved.model)
    assert_select "input[name='reward_model[coin_share]'][value='70'][max='70']"
  end

  test "cash model preview is temporary and campaign activation reserves the deduplicated assignment roster" do
    assignment, = make_assignment
    section = @institute.sections.create!(name: "Cash class", code: "CASH", capacity: 20)
    @user.update_columns(section_id: section.id)
    class_assignment = @institute.assignments.create!(title: "Class assignment", start_date: @day - 1, end_date: @day + 7,
      assignment_type: "section", active: true)
    class_assignment.assignment_sections.create!(section: section)
    sign_in @admin

    get admin_rewards_models_path
    assert_select "a", text: "New reward model", count: 1
    assert_select "a", text: "New probability model", count: 0
    get new_admin_rewards_model_path(distribution: "probability")
    assert_select "h1", text: "New reward model"
    assert_select "label", text: "Coin winners (%)"
    assert_no_difference "Rewards::Model.count" do
      post admin_rewards_models_path, params: { reward_model: { name: "Probability model", status: "active", distribution: "probability",
        outcomes: { "0" => { kind: "better_luck", probability: "100" } } } }
      assert_response :unprocessable_entity
    end

    model_form = { name: "Cash model", status: "active", winning_share: "100.00", coin_share: "0",
      outcomes: { "0" => { category: "Cash prize", winner_share: "50", budget_share: "100" } } }
    assert_no_difference "Rewards::Model.count" do
      post preview_admin_rewards_models_path(live: 1), params: { reward_model: model_form.merge(budget_rupees: "1000"), sample_population: "200" }
      assert_response :success
      assert_select "[data-budget-allocated='1000']"
    end
    post admin_rewards_models_path, params: { reward_model: model_form.merge(budget_rupees: "127"), sample_population: "200" }
    assert_redirected_to admin_rewards_models_path
    model = Rewards::Model.find_by!(name: "Cash model").current_version
    assert_equal 127, model.budget_rupees
    assert_equal 10_000, model.winning_share
    assert_nil model.coin_amount
    post duplicate_admin_rewards_model_path(model.model)
    copy = Rewards::Model.budgeted.find_by!(name: "Copy of Cash model")
    assert_redirected_to edit_admin_rewards_model_path(copy)
    assert_equal model.outcomes, copy.current_version.outcomes
    assert_equal 127, copy.current_version.budget_rupees

    get new_admin_rewards_campaign_path
    assert_select "input[name='reward_campaign[budget_rupees]']:not([value])"
    form = { name: "Budgeted campaign", status: "draft", institute_ids: [ @institute.id ], assignment_ids: [ assignment.id, class_assignment.id ],
      starts_on: @day, ends_on: @day + 7, model_version_id: model.id, budget_rupees: "127",
      triggers: { first_login: { enabled: "1", limit: "day" } } }
    post preview_admin_rewards_campaigns_path, params: { reward_campaign: form }
    assert_response :success
    assert_equal 1, response.parsed_body.fetch("population")
    assert_includes response.parsed_body.fetch("html"), "₹127"

    assert_no_difference [ "Rewards::Campaign.count", "Rewards::BudgetPlan.count" ] do
      post admin_rewards_campaigns_path, params: { campaign_status: "active", reward_campaign: form.merge(budget_rupees: "127.50") }
      assert_response :unprocessable_entity
    end
    assert_difference [ "Rewards::BudgetPlan.count", "Rewards::BudgetEntry.count" ], 1 do
      post admin_rewards_campaigns_path, params: { campaign_status: "active", reward_campaign: form }
      assert_redirected_to admin_rewards_root_path
    end
    campaign = Rewards::Campaign.find_by!(name: "Budgeted campaign")
    original = campaign.current_version
    plan = campaign.budget_plan
    assert_equal 127, plan.summary["allocated_rupees"]
    assert_equal 12_700, plan.entries.sole.amount

    patch admin_rewards_campaign_path(campaign), params: { expected_version_id: original.id,
      campaign_status: "active", reward_campaign: form.merge(budget_rupees: "128") }
    assert_response :unprocessable_entity
    assert_equal original.id, campaign.reload.current_version.id
    assert_select "input[name='reward_campaign[budget_rupees]'][type='number'][value='127'][disabled]"

    newcomer = User.create!(first_name: "New", last_name: "Participant", email: "new-cash-participant@example.com", role: "participant",
      active: true, institute: @institute, section: section, password: "test-password-123")
    participant = Participant.create!(user: newcomer, institute: @institute, section_id: section.id, enrollment_date: @day)
    assert_equal 2, Rewards::AssignmentRoster.new(original).count
    assert_not plan.entries.exists?(participant_id: participant.id)

    patch admin_rewards_campaign_path(campaign), params: { expected_version_id: original.id,
      campaign_status: "inactive", reward_campaign: form }
    assert_redirected_to admin_rewards_root_path
    paused = campaign.reload.current_version
    assert_equal "inactive", paused.status
    assert_no_difference [ "Rewards::BudgetPlan.count", "Rewards::BudgetEntry.count" ] do
      patch admin_rewards_campaign_path(campaign), params: { expected_version_id: paused.id,
        campaign_status: "active", reward_campaign: form }
      assert_redirected_to admin_rewards_root_path
    end
    assert_equal plan.id, campaign.reload.budget_plan.id
    event = Rewards::CaptureEvent.login(newcomer)
    RewardEventJob.perform_now(participant.id)
    assert_not Rewards::Card.exists?(campaign: campaign, event: event)

    post duplicate_admin_rewards_campaign_path(campaign)
    duplicate = Rewards::Campaign.find_by!(name: "Copy of Budgeted campaign")
    assert_equal 127, duplicate.current_version.budget_rupees
    assert_nil duplicate.budget_plan
  end

  test "custom allocations use the main pool for preview, activation and later status changes" do
    sign_in @admin
    assignment, = make_assignment
    main = cash_model(@admin, budget: 1000)
    alternate = cash_model(@admin, name: "Special", budget: 600)
    form = { name: "One pool", institute_ids: [ @institute.id ], assignment_ids: [ assignment.id ],
      starts_on: @day, ends_on: @day + 2, model_version_id: main.id, daily_schedule: "1",
      calendar: { "2" => alternate.id }, budget_overrides: { "2" => "600" },
      triggers: { first_login: { enabled: "1", limit: "day" } } }
    post preview_admin_rewards_campaigns_path, params: { reward_campaign: form }
    assert_response :success
    assert_equal({ "1" => "200", "2" => "600", "3" => "200" }, response.parsed_body.fetch("amounts"))
    assert_no_difference "Rewards::BudgetPlan.count" do
      post admin_rewards_campaigns_path, params: { campaign_status: "active", reward_campaign: form.merge(budget_overrides: { "1" => "1001" }) }
      assert_response :unprocessable_entity
    end
    post admin_rewards_campaigns_path, params: { campaign_status: "active", reward_campaign: form }
    assert_redirected_to admin_rewards_root_path
    campaign = Rewards::Campaign.find_by!(name: "One pool")
    version = campaign.current_version
    assert_equal [ 20000, 60000, 20000 ], campaign.budget_plan.entries.order(:earning_day).pluck(:amount)
    get edit_admin_rewards_campaign_path(campaign)
    assert_select "input[type=hidden][name='reward_campaign[budget_overrides][2]'][value='600']", count: 2
    assert_select ".reward-daily-preview tfoot td", text: "₹1,000"
    patch admin_rewards_campaign_path(campaign), params: { expected_version_id: version.id,
      campaign_status: "inactive", reward_campaign: form.merge(daily_budgets: version.daily_budgets) }
    assert_redirected_to admin_rewards_root_path
    assert_equal 1000, campaign.reload.current_version.budget_rupees
  end

  test "daily campaign preview, validation, activation and frozen edits use the same schedule" do
    assignment, = make_assignment
    sign_in @admin
    model = Rewards::Model.new(distribution: "budgeted").save_version!(name: "Daily cash", status: "active",
      actor: @admin, description: "", winning_share: 10_000, coin_share: 0,
      outcomes: [ { "category" => "Prize", "winner_share" => 10_000, "budget_share" => 10_000 } ])
    form = { name: "Daily rewards", status: "draft", institute_ids: [ @institute.id ], assignment_ids: [ assignment.id ],
      starts_on: @day, ends_on: @day + 1, model_version_id: model.id, daily_schedule: "1",
      calendar: { "1" => model.id }, daily_budgets: { "1" => "125", "2" => "250" },
      triggers: { first_login: { enabled: "1", limit: "day" } } }
    post preview_admin_rewards_campaigns_path, params: { reward_campaign: form }
    assert_response :success
    assert_includes response.parsed_body.fetch("html"), "₹375"
    assert_no_difference "Rewards::BudgetPlan.count" do
      [ "", "0", "12.5" ].each do |value|
        post admin_rewards_campaigns_path, params: { campaign_status: "active",
          reward_campaign: form.merge(daily_budgets: { "1" => "125", "2" => value }) }
        assert_response :unprocessable_entity
      end
    end
    post admin_rewards_campaigns_path, params: { campaign_status: "active", reward_campaign: form }
    assert_redirected_to admin_rewards_root_path
    campaign = Rewards::Campaign.find_by!(name: "Daily rewards")
    version = campaign.current_version
    assert_equal 375, version.budget_rupees
    assert_equal [ 12500, 25000 ], campaign.budget_plan.entries.order(:earning_day).pluck(:amount)
    get edit_admin_rewards_campaign_path(campaign)
    assert_select "fieldset.reward-schedule[disabled]"
    assert_select "input[type=hidden][name='reward_campaign[daily_budgets][2]'][value='250']"
    [ { daily_budgets: { "1" => "250", "2" => "125" } }, { calendar: {} } ].each do |change|
      patch admin_rewards_campaign_path(campaign), params: { expected_version_id: version.id, campaign_status: "active",
        reward_campaign: form.merge(change) }
      assert_response :unprocessable_entity
    end
    assert_no_difference "Rewards::BudgetEntry.count" do
      %w[inactive active].each do |status|
        patch admin_rewards_campaign_path(campaign), params: { expected_version_id: campaign.current_version.id,
          campaign_status: status, reward_campaign: form }
        assert_redirected_to admin_rewards_root_path
      end
    end
  end

  test "explicit login earns a hidden outcome and reveal credits it once" do
    travel_to Time.utc(2026, 12, 2, 5) do
      @day = Rewards::ZONE.today
      campaign = make_campaign(triggers: { "first_login" => { "limit" => "day" },
        "timed_login" => { "limit" => "day", "time" => "10:30" } })
      @user.update_columns(encrypted_password: Devise::Encryptor.digest(User, "Reward-test-password-123"))
      post user_session_path, params: { user: { login: @user.email, password: "incorrect-password" } }
      assert_not Rewards::Event.exists?(participant_id: @student.id)
      post user_session_path, params: { user: { login: @user.email, password: "Reward-test-password-123" } }
      assert_redirected_to participant_portal_root_path
      card = Rewards::Card.find_by!(campaign: campaign)
      assert_equal %w[first_login timed_login], card.trigger_keys.sort
      assert_nil card.scratched_at
      assert_not card.wallet.ledger_entries.exists?

      get participant_portal_rewards_path
      assert_response :success
      assert_select ".reward-earned-notice:not([hidden]) a", text: "Scratch now"
      assert_select "meta[name='turbo-cache-control'][content='no-cache']", count: 1
      assert_select "button", text: "Reveal reward"
      assert_select "dialog:not([open]) progress[aria-label='Scratch progress']", count: 1
      assert_select "dialog button", text: "Reveal without scratching"
      assert_select ".scratch-pagination", count: 0
      assert_select ".reward-outcome", count: 0
      assert_select "#reward-result, .scratch-confetti", count: 0
      assert_not_includes response.body, "Private award"

      2.times do
        post participant_portal_reveal_reward_card_path(card, format: :json), params: { outcome: "coins", amount: 1 }
        assert_response :success
        assert_equal({ "status" => "scratched", "outcome" => "money", "amount" => 12_050, "category" => "Private award" }, response.parsed_body)
      end
      assert_equal 1, card.wallet.ledger_entries.count
      assert_equal [ 12_050, 0, 12_050 ], card.wallet.balance_snapshot
      post participant_portal_reveal_reward_card_path(card)
      assert_redirected_to participant_portal_rewards_path(revealed: card.id, anchor: "reward-result")
      assert_equal 1, card.wallet.ledger_entries.count
      get participant_portal_rewards_path(revealed: card.id)
      assert_response :success
      assert_select "#reward-result", text: /120\.50/
      assert_select "#reward-result[role='status'][data-outcome='money']:not([data-fresh-reveal])"
      assert_select "#reward-result .scratch-confetti", count: 0
      assert_select ".scratch-history-list p", text: "Scratch card reward"
    end
  end

  test "interactive reveal refreshes the cards and wallet in place and an expired card displays no outcome" do
    campaign = make_campaign(triggers: { "first_login" => { "limit" => "day" } })
    Rewards::CaptureEvent.login(@user)
    RewardEventJob.perform_now(@student.id)
    card = Rewards::Card.find_by!(campaign: campaign)
    sign_in @user
    stream_headers = { "Accept" => "text/vnd.turbo-stream.html" }

    9.times do |index|
      event = card.event.dup
      event.assign_attributes(first_login: false, source_key: "pagination-#{index}")
      event.save!
      duplicate = card.dup
      duplicate.assign_attributes(event: event)
      duplicate.save!
    end

    2.times do |attempt|
      post participant_portal_reveal_reward_card_path(card, card_page: 2), headers: stream_headers
      assert_response :success
      assert_equal "text/vnd.turbo-stream.html", response.media_type
      assert_select "turbo-stream[action='update'][target='scratch-dialog-result'] .scratch-result[data-outcome='money']", text: /120\.50/
      assert_select ".scratch-result[data-fresh-reveal] .scratch-confetti[aria-hidden='true']", count: attempt.zero? ? 1 : 0
      assert_select "turbo-stream[action='update'][target='participant-rewards-dashboard'] .scratch-balance-cash dd", text: /120\.50/
      assert_select ".scratch-history-list p", text: "Scratch card reward"
      assert_select ".scratch-ticket[data-status='scratched']", count: 1
      assert_select ".scratch-pagination[aria-label='Scratch card pages'] [aria-current='page']", text: "2"
      assert_select ".scratch-pagination a[rel='prev'][href=?]", participant_portal_rewards_path(anchor: "reward-card-list")
      assert_select ".scratch-pagination a[rel='next']", count: 0
      assert_select ".scratch-pagination a[href*='/reveal']", count: 0
    end
    assert_equal 1, card.wallet.ledger_entries.count

    expired = card.wallet.cards.available.first
    expired.update!(expires_at: 1.minute.ago)
    assert_no_difference "Rewards::LedgerEntry.count" do
      post participant_portal_reveal_reward_card_path(expired), headers: stream_headers
      assert_response :success
      assert_select "#reward-result", count: 0
      assert_select ".scratch-result[data-outcome='expired'] strong", text: "This card has expired"
      assert_select ".scratch-result .scratch-confetti", count: 0
      post participant_portal_reveal_reward_card_path(expired)
      assert_redirected_to participant_portal_rewards_path
    end
    assert_nil expired.reload.scratched_at
  end

  test "assignment start uses a POST and a valid submission combines its two triggers" do
    assignment, question = make_assignment
    triggers = {
      "assignment_start" => { "limit" => "assignment" },
      "assignment_submit" => { "limit" => "assignment" },
      "selected_question" => { "limit" => "assignment", "question_ids" => [ question.id ] }
    }
    campaign = make_campaign(triggers: triggers, assignment_ids: [ assignment.id ])
    sign_in @user

    get take_assignment_participant_portal_assignment_path(assignment, date: @day)
    assert_response :success
    assert_not Rewards::Event.exists?(kind: "assignment_start", assignment_id: assignment.id)

    post start_participant_portal_assignment_path(assignment, date: @day)
    assert_response :see_other
    assert_equal 1, Rewards::Card.where(campaign: campaign).count
    follow_redirect!
    assert_select ".reward-earned-notice:not([hidden])"
    post start_participant_portal_assignment_path(assignment, date: @day)
    follow_redirect!
    assert_select ".reward-earned-notice:not([hidden])", count: 0

    post submit_participant_portal_assignment_path(assignment, date: @day), params: { responses: { question.id => { answer: "" } } }
    assert_response :unprocessable_entity
    assert_not Rewards::Event.exists?(kind: "assignment_submit", assignment_id: assignment.id)
    assert_no_difference "AssignmentResponse.count" do
      post submit_participant_portal_assignment_path(assignment, date: @day),
        params: { responses: { questions(:required_question).id => { answer: "Unavailable" } } }
    end
    assert_response :unprocessable_entity
    post submit_participant_portal_assignment_path(assignment, date: @day), params: { responses: { question.id => { answer: "Done" } } }
    assert_response :redirect
    cards = Rewards::Card.where(campaign: campaign).order(:id)
    assert_equal 2, cards.count
    assert_equal %w[assignment_submit selected_question], cards.last.trigger_keys.sort
    assert_equal assignment.id, cards.last.assignment_id
    follow_redirect!
    assert_select "#assignment-scratch-card .scratch-dialog"
    assert_includes response.body, participant_portal_reveal_reward_card_path(cards.last, inline: true)
    assert_nil cards.last.scratched_at
  end

  test "a busy issuance preserves the assignment and the queued event catches up" do
    assignment, question = make_assignment
    campaign = make_campaign(assignment_ids: [ assignment.id ], triggers: { "assignment_submit" => { "limit" => "day" } })
    sign_in @user
    issuer = Rewards::IssueCards.new(@student.id)

    issuer.stub(:call, ->(**) { raise ActiveRecord::LockWaitTimeout }) do
      Rewards::IssueCards.stub(:new, issuer) do
        post submit_participant_portal_assignment_path(assignment, date: @day), params: { responses: { question.id => { answer: "Done" } } }
      end
    end
    assert_redirected_to participant_portal_root_path(date: @day)
    assert Rewards::Event.pending.exists?(participant_id: @student.id, kind: "assignment_submit")
    assert_not Rewards::Card.exists?(campaign: campaign)
    follow_redirect!
    assert_select ".reward-earned-notice:not([hidden])", count: 0

    RewardEventJob.perform_now(@student.id)
    card = Rewards::Card.find_by!(campaign: campaign)
    get participant_portal_available_rewards_path
    assert_response :success
    assert_equal({ "card_id" => card.id, "scratch_url" => participant_portal_rewards_path(open_card: card.id, anchor: "reward-card-list") }, response.parsed_body)
  end

  test "a delayed browser submission waits for its own card even if an older card is ready" do
    assignment, question = make_assignment
    older_campaign = make_campaign(triggers: { "first_login" => { "limit" => "day" } })
    Rewards::CaptureEvent.login(@user)
    RewardEventJob.perform_now(@student.id)
    older_card = Rewards::Card.find_by!(campaign: older_campaign)
    campaign = make_campaign(assignment_ids: [ assignment.id ], triggers: { "assignment_submit" => { "limit" => "day" } })
    sign_in @user
    headers = { "Accept" => "text/vnd.turbo-stream.html, text/html" }
    issuer = Rewards::IssueCards.new(@student.id)

    issuer.stub(:call, ->(**) { raise ActiveRecord::LockWaitTimeout }) do
      Rewards::IssueCards.stub(:new, issuer) do
        post submit_participant_portal_assignment_path(assignment, date: @day), headers: headers,
          params: { responses: { question.id => { answer: "Done" } } }
      end
    end
    event = Rewards::Event.find_by!(participant_id: @student.id, kind: "assignment_submit", assignment_id: assignment.id)
    availability_path = participant_portal_available_rewards_path(assignment_event_id: event.id)
    assert_redirected_to participant_portal_root_path(date: @day)
    follow_redirect!
    assert_response :success
    assert_select "[data-assignment-reward-url-value=?]", availability_path
    assert_select ".scratch-dialog", count: 0
    get availability_path, headers: headers
    assert_response :accepted

    RewardEventJob.perform_now(@student.id)
    card = Rewards::Card.find_by!(campaign: campaign)
    get availability_path, headers: headers
    assert_response :success
    assert_select "turbo-stream[action=replace][target=assignment-scratch-card]"
    assert_includes response.body, participant_portal_reveal_reward_card_path(card, inline: true)
    assert_not_includes response.body, participant_portal_reveal_reward_card_path(older_card, inline: true)
    assert_nil card.scratched_at

    get participant_portal_available_rewards_path(assignment_event_id: older_card.event_id), headers: headers
    assert_response :not_found
  end

  test "a browser submission that does not earn a card still goes to the dashboard" do
    assignment, question = make_assignment
    sign_in @user

    assert_no_difference "Rewards::Card.count" do
      post submit_participant_portal_assignment_path(assignment, date: @day),
        headers: { "Accept" => "text/vnd.turbo-stream.html, text/html" },
        params: { responses: { question.id => { answer: "Done" } } }
    end
    assert_redirected_to participant_portal_root_path(date: @day)
    follow_redirect!
    assert_select "#assignment-scratch-card", count: 0
  end

  test "an omitted required answer prevents any submission or reward" do
    assignment, selected_question = make_assignment
    required_question = @institute.questions.create!(title: "Another required question", question_type: "short_answer", required: true, active: true)
    optional_question = @institute.questions.create!(title: "Optional question", question_type: "short_answer", required: false, active: true)
    future_question = @institute.questions.create!(title: "Future required question", question_type: "short_answer", required: true, active: true, from_day: 3)
    assignment.assignment_questions.create!(question: required_question, order_number: 2)
    assignment.assignment_questions.create!(question: optional_question, order_number: 3)
    assignment.assignment_questions.create!(question: future_question, order_number: 4)
    campaign = make_campaign(assignment_ids: [ assignment.id ], triggers: {
      "assignment_submit" => { "limit" => "day" },
      "selected_question" => { "limit" => "day", "question_ids" => [ selected_question.id ] }
    })
    sign_in @user
    path = submit_participant_portal_assignment_path(assignment, date: @day)
    answers = { selected_question.id => { answer: "Completed" } }

    assert_no_difference [ "AssignmentResponse.count", "AssignmentResponseLog.count", "Rewards::Event.count" ] do
      post path, params: { responses: answers }
      assert_response :unprocessable_entity
      assert_includes response.body, required_question.title
    end
    RewardEventJob.perform_now(@student.id)
    assert_not Rewards::Card.exists?(campaign: campaign)

    answers[required_question.id] = { answer: "Also completed" }
    post path, params: { responses: answers }
    assert_redirected_to participant_portal_root_path(date: @day)
    RewardEventJob.perform_now(@student.id)
    assert_equal %w[assignment_submit selected_question], Rewards::Card.find_by!(campaign: campaign).trigger_keys.sort
  end

  test "stale campaign form cannot reactivate a paused campaign" do
    campaign = make_campaign(triggers: { "first_login" => { "limit" => "day" } })
    original = campaign.current_version
    attributes = { name: campaign.name, status: "active", starts_on: @day, ends_on: @day + 7,
      budget_rupees: original.budget_rupees, model_version_id: original.model_version_id, daily_schedule: "0", assignment_ids: original.assignment_ids, institute_ids: [ @institute.id ],
      triggers: { first_login: { enabled: "1", limit: "day" } } }
    sign_in @admin
    get edit_admin_rewards_campaign_path(campaign)
    assert_select "input[name='expected_version_id'][value='#{original.id}']"

    patch admin_rewards_campaign_path(campaign), params: { expected_version_id: original.id,
      reward_campaign: attributes.merge(status: "inactive") }
    assert_redirected_to admin_rewards_root_path
    paused = campaign.reload.current_version

    assert_no_difference [ "Rewards::CampaignVersion.count", "Rewards::Audit.count" ] do
      patch admin_rewards_campaign_path(campaign), params: { expected_version_id: original.id, reward_campaign: attributes }
      assert_response :conflict
      assert_includes response.body, "Open version #{paused.id}"
      assert_select "a", text: "Open current version"
    end
    assert_equal "inactive", campaign.reload.status
  end

  test "model preview preserves the expected revision and stale model edits are rejected" do
    original = cash_model(@admin, name: "Original model")
    model = original.model
    form = { name: "First update", status: "active", budget_rupees: "200", winning_share: "100", coin_share: "0",
      outcomes: { "0" => { category: "Prize", winner_share: "100", budget_share: "100" } } }
    sign_in @admin
    get edit_admin_rewards_model_path(model)
    assert_select "input[name='expected_version_id'][value='#{original.id}']"

    patch admin_rewards_model_path(model), params: { expected_version_id: original.id, reward_model: form }
    assert_redirected_to admin_rewards_models_path
    latest = model.reload.current_version

    stale = { expected_version_id: original.id, reward_model: form.merge(name: "Stale update") }
    patch preview_admin_rewards_models_path, params: stale.merge(editing_id: model.id, sample_population: 100)
    assert_response :success
    assert_select "input[name='expected_version_id'][value='#{original.id}']"

    assert_no_difference [ "Rewards::ModelVersion.count", "Rewards::Audit.count" ] do
      patch admin_rewards_model_path(model), params: stale
      assert_response :conflict
      assert_includes response.body, "Open version #{latest.id}"
      patch admin_rewards_model_path(model), params: { reward_model: form }
      assert_response :conflict
    end
    assert_equal "First update", model.reload.name
  end

  test "master payout report exports sheets and institute admins only see their own awards" do
    campaign = make_campaign(triggers: { "first_login" => { "limit" => "day" } })
    Rewards::CaptureEvent.login(@user)
    RewardEventJob.perform_now(@student.id)
    card = Rewards::Card.find_by!(campaign: campaign)
    Rewards::RevealCard.call(card)

    sign_in @admin
    get admin_rewards_reports_path
    assert_response :success
    assert_select "th", text: /#{campaign.name}/
    get admin_rewards_payouts_path
    assert_response :success
    assert_select "button", text: "Reserve balance"
    post admin_rewards_payouts_path, params: { wallet_id: card.wallet_id }
    assert_response :see_other
    payout = Rewards::Payout.find_by!(wallet_id: card.wallet_id)
    assert_equal 12_050, payout.amount
    get admin_rewards_payouts_path
    assert_response :success
    assert_select "section[aria-labelledby='reward-payout-queue'] #payout-#{payout.id} summary", text: "Record UPI transfer"
    assert_select "#payout-#{payout.id} details:not([open]) > summary", text: "More actions"
    patch admin_rewards_payout_path(payout), params: { reward_payout: { action: "pay", paid_on: @day, reference: "TX-123", remarks: "=1+1 <ok>" } }
    assert_response :see_other
    assert_equal "paid", payout.reload.status
    assert_equal 0, card.wallet.available_cash
    get admin_rewards_payouts_path(status: "paid")
    assert_select "section[aria-labelledby='reward-payout-history'] #payout-#{payout.id}", text: /TX-123/
    assert_select "#reward-payout-queue", count: 0

    get admin_rewards_payouts_path(format: :xls), params: { campaign_id: campaign.id, status: "paid", from: @day, to: @day }
    assert_response :success
    assert_includes response.media_type, "application/vnd.ms-excel"
    assert_includes response.body, "TX-123"
    assert_includes response.body, '<Data ss:Type="String">=1+1 &lt;ok&gt;</Data>'

    sign_out @admin
    sign_in users(:one)
    get institute_admin_rewards_path, params: { institute_id: @institute.id }
    assert_response :success
    assert_not_includes response.body, campaign.name
    get admin_rewards_payouts_path(format: :xls)
    assert_response :redirect
  end

  test "report PDF exports all matching rows and preserves institute access" do
    campaign = make_campaign(name: "PDF campaign", triggers: { "first_login" => { "limit" => "day" } })
    Rewards::CaptureEvent.login(@user)
    RewardEventJob.perform_now(@student.id)
    base = Rewards::Card.find_by!(campaign: campaign)
    Rewards::RevealCard.call(base)
    31.times do |index|
      event = base.event.dup
      event.assign_attributes(first_login: false, source_key: "pdf-#{index}", assignment_id: index + 1,
        assignment_name: "PDF assignment #{index + 1}")
      event.save!
      card = base.dup
      card.assign_attributes(event: event, assignment_id: event.assignment_id, assignment_name: event.assignment_name)
      card.save!
      Rewards::Match.create!(event: event, campaign_version: base.campaign_version, model_version: base.model_version,
        institute_id: @institute.id)
    end
    sign_in @admin
    get admin_rewards_reports_path
    assert_select "form button[formaction=?]", admin_rewards_reports_path(format: :pdf), text: "Download PDF"

    print_html = nil
    renderer = ->(html, **) { print_html = Nokogiri::HTML(html); "%PDF-test" }
    FerrumPdfGenerator.stub(:render, renderer) do
      get admin_rewards_reports_path(format: :pdf), params: { campaign_id: campaign.id, from: @day, to: @day,
        assignment_id: "", campaign_page: 2, participant_page: 2 }
      assert_response :success
      assert_equal "application/pdf", response.media_type
      assert_includes response.headers["Content-Disposition"], "attachment"
      assert_includes response.headers["Cache-Control"], "no-store"
      assert_equal 32, print_html.css(".reward-report-campaigns tbody tr").size
      assert_equal 32, print_html.css(".reward-report-participants tbody tr").size
      assert_includes print_html.text, "PDF assignment 31"
      assert_includes print_html.text, "Top 5 earners"
      assert_equal [ "Institute", "Campaign", "From", "Through" ], print_html.css(".report-filters dt").map(&:text)

      get admin_rewards_reports_path(format: :pdf), params: { campaign_id: "", to: @day - 1 }
      assert_response :success
      assert_includes print_html.text, "No campaign activity matches these filters."
      assert_empty print_html.css(".reward-report-participants tbody tr")

      sign_out @admin
      sign_in users(:one)
      get institute_admin_rewards_path(format: :pdf), params: { institute_id: @institute.id }
      assert_response :success
      assert_equal institutes(:one).name, print_html.at_css(".report-filters dd").text
      assert_not_includes print_html.text, campaign.name
      assert_empty print_html.css(".reward-report-participants tbody tr")
    end

    get admin_rewards_reports_path(format: :pdf)
    assert_response :redirect
  end

  test "only the assigned operator can act on a payout until a confirmed handoff" do
    next_operator = User.create!(role: :master_admin, username: "second-payout-admin", password: "Test-password-only-123",
      first_name: "Second operator", active: true)
    campaign = make_campaign(triggers: { "first_login" => { "limit" => "day" } })
    Rewards::CaptureEvent.login(@user)
    RewardEventJob.perform_now(@student.id)
    card = Rewards::RevealCard.call(Rewards::Card.find_by!(campaign: campaign))
    payout = Rewards::ManagePayout.reserve!(card.wallet, actor: @admin)
    pay = { action: "pay", paid_on: @day, reference: "HANDOFF-123" }
    handoff = { action: "handoff", next_operator_id: next_operator.id, confirm_handoff: "1" }

    sign_in next_operator
    post admin_rewards_payouts_path, params: { wallet_id: card.wallet_id }
    assert_match /assigned to another operator/, flash[:alert]
    get admin_rewards_payouts_path
    assert_select "#payout-#{payout.id} summary", text: "Payout details"
    assert_select "#payout-#{payout.id} form", count: 0
    patch admin_rewards_payout_path(payout), params: { reward_payout: pay }
    assert_match /assigned to another operator/, flash[:alert]
    patch admin_rewards_payout_path(payout), params: { reward_payout: handoff }
    assert_match /assigned to another operator/, flash[:alert]

    sign_out next_operator
    sign_in @admin
    patch admin_rewards_payout_path(payout), params: { reward_payout: handoff }
    assert_match /pending/, flash[:alert]
    patch admin_rewards_payout_path(payout), params: { reward_payout: { action: "hold" } }
    get admin_rewards_payouts_path
    assert_select "#payout-#{payout.id} h4", text: "Hand off payout"
    assert_select "#payout-#{payout.id} input[type=submit][value='Resume payout']"
    patch admin_rewards_payout_path(payout), params: { reward_payout: handoff.except(:confirm_handoff) }
    assert_match /Verify the transfer status/, flash[:alert]
    patch admin_rewards_payout_path(payout), params: { reward_payout: handoff }
    assert_equal next_operator.id, payout.reload.current_operator_id
    assert_equal @admin.id, payout.reserved_by_id
    audit = Rewards::Audit.find_by!(subject_type: "Rewards::Payout", subject_id: payout.id, action: "handoff")
    assert_equal @admin.id, audit.actor_id
    assert_equal next_operator.id, audit.details["operator_id"]
    patch admin_rewards_payout_path(payout), params: { reward_payout: { action: "resume" } }
    assert_match /assigned to another operator/, flash[:alert]

    sign_out @admin
    sign_in next_operator
    patch admin_rewards_payout_path(payout), params: { reward_payout: { action: "resume" } }
    patch admin_rewards_payout_path(payout), params: { reward_payout: pay }
    assert_equal "paid", payout.reload.status
    assert_equal next_operator.id, payout.paid_by_id
    assert_equal 1, card.wallet.ledger_entries.where(payout_id: payout.id).count
  end

  test "master admin installs missing templates without replacing an edited starter" do
    cash_starter = Rewards::Model.new(template_code: "A", distribution: "budgeted")
    cash_version = cash_starter.save_version!(name: "Edited cash A", status: "active", description: "", actor: @admin,
      winning_share: 3_000, coin_share: 0, outcomes: [ { "category" => "Jackpot", "winner_share" => 100, "budget_share" => 10_000 } ])
    sign_in users(:one)
    assert_no_difference "Rewards::Model.count" do
      post install_templates_admin_rewards_models_path
      assert_response :redirect
    end

    sign_in @admin
    get admin_rewards_models_path
    assert_select "button", text: "Install A–G templates"
    assert_difference [ "Rewards::Model.count", "Rewards::Audit.count" ], 6 do
      post install_templates_admin_rewards_models_path
      assert_redirected_to admin_rewards_models_path
    end
    assert_equal ("A".."G").to_a, Rewards::Model.budgeted.order(:template_code).pluck(:template_code)
    assert Rewards::Audit.exists?(actor_id: @admin.id, subject_id: Rewards::Model.budgeted.find_by!(template_code: "G").id, subject_type: "Rewards::Model")
    follow_redirect!
    assert_select "button", text: "Install A–G templates", count: 0
    assert_no_difference [ "Rewards::ModelVersion.count", "Rewards::Audit.count" ] do
      post install_templates_admin_rewards_models_path
    end
  end

  test "overlap confirmation follows the submitted form and matching campaign revisions" do
    existing = make_campaign(name: "Existing campaign", triggers: { "first_login" => { "limit" => "day" } })
    original = existing.current_version
    attributes = { name: "Additional campaign", status: "draft", starts_on: @day, ends_on: @day + 7,
      institute_ids: [ @institute.id ], assignment_ids: original.assignment_ids, model_version_id: original.model_version_id,
      triggers: { timed_login: { enabled: "1", limit: "day", time: "00:00" } } }
    sign_in @admin

    assert_no_difference [ "Rewards::Campaign.count", "Rewards::CampaignVersion.count", "Rewards::Audit.count" ] do
      post admin_rewards_campaigns_path, params: { campaign_status: "active", reward_campaign: attributes }
      assert_response :unprocessable_entity
      assert_select "[role=alert] li", text: "Existing campaign"
      assert_select "form[action=?] button[name=confirm_overlap]", admin_rewards_campaigns_path
    end
    token = css_select("button[name=confirm_overlap]").sole["value"]
    changed_attributes = attributes.merge(name: "Renamed campaign")
    post admin_rewards_campaigns_path, params: { confirm_overlap: token, reward_campaign: changed_attributes }
    assert_response :unprocessable_entity
    token = css_select("button[name=confirm_overlap]").sole["value"]

    existing.save_version!(original.attributes.slice(*Rewards::CampaignVersion::CONFIG_ATTRIBUTES).merge("name" => "Revised existing campaign"),
      actor: @admin, expected_version_id: original.id)
    post admin_rewards_campaigns_path, params: { confirm_overlap: token, reward_campaign: changed_attributes }
    assert_response :unprocessable_entity
    assert_select "[role=alert] li", text: "Revised existing campaign"
    token = css_select("button[name=confirm_overlap]").sole["value"]

    assert_difference "Rewards::Campaign.count" do
      post admin_rewards_campaigns_path, params: { confirm_overlap: token, reward_campaign: changed_attributes }
      assert_redirected_to admin_rewards_root_path
    end
    event = Rewards::CaptureEvent.login(@user)
    RewardEventJob.perform_now(@student.id)
    assert_equal [ "Renamed campaign", "Revised existing campaign" ], Rewards::Card.where(event: event).joins(:campaign_version)
      .order("reward_campaign_versions.name").pluck("reward_campaign_versions.name")
  end

  test "participant can read current earning rules before receiving a card" do
    assignment, = make_assignment
    other_assignment = @institute.assignments.create!(title: "Unassigned", start_date: @day - 1, end_date: @day + 7,
      assignment_type: "individual", active: true)
    other_institute = institutes(:one)
    other_institute.update_columns(active: true)
    triggers = { "timed_login" => { "limit" => "day", "time" => "10:30" } }
    campaign = make_campaign(name: "Local earning campaign", rules: "Check in each day.", triggers: triggers, assignment_ids: [ assignment.id ])
    other_assignment.assignment_participants.create!(participant: @student)
    make_campaign(name: "Unassigned campaign", triggers: triggers, assignment_ids: [ other_assignment.id ])
    other_assignment.assignment_participants.delete_all
    other = other_institute.assignments.create!(title: "Foreign", start_date: @day, end_date: @day + 7,
      assignment_type: "individual", active: true)
    section = other_institute.sections.create!(name: "Foreign roster", code: "FOREIGN", capacity: 20)
    account = other_institute.users.create!(first_name: "Other", email: "other-rewards@example.com",
      password: "Local-test-only-123", role: :participant, active: true, section: section)
    other_student = Participant.create!(user: account, institute: other_institute, section_id: section.id, enrollment_date: @day)
    other.assignment_participants.create!(participant: other_student)
    make_campaign(name: "Other institute campaign", triggers: triggers, institute_ids: [ other_institute.id ], assignment_ids: [ other.id ])
    make_campaign(name: "Future campaign", triggers: triggers, starts_on: @day + 1)
    sign_in @user

    get participant_portal_rewards_path
    assert_select ".scratch-ticket", count: 0
    assert_select ".scratch-earning-rules" do
      assert_select "summary", text: "How to earn"
      assert_select "h2", count: 1
      assert_select "h2", text: campaign.name
      assert_select "li", text: /10:30 IST.*once per day/m
      assert_select "p", text: "Check in each day."
    end
  end

  test "earning rules show selected-question triggers only for questions on accessible assignments" do
    visible_assignment, visible_question = make_assignment
    inaccessible_assignment = @institute.assignments.create!(title: "Unassigned questions", start_date: @day - 1,
      end_date: @day + 7, assignment_type: "individual", active: true)
    inaccessible_question = @institute.questions.create!(title: "Restricted question", question_type: "short_answer", active: true)
    inaccessible_assignment.assignment_questions.create!(question: inaccessible_question)
    assignments = [ visible_assignment.id, inaccessible_assignment.id ]
    restricted = { "selected_question" => { "limit" => "day", "question_ids" => [ inaccessible_question.id ] } }
    make_campaign(name: "Restricted question campaign", triggers: restricted, assignment_ids: assignments)
    make_campaign(name: "Login and restricted question", triggers: restricted.merge("first_login" => { "limit" => "day" }), assignment_ids: assignments)
    make_campaign(name: "Accessible question campaign", assignment_ids: assignments,
      triggers: { "selected_question" => { "limit" => "day", "question_ids" => [ visible_question.id, inaccessible_question.id ] } })

    sign_in @user
    get participant_portal_rewards_path
    assert_response :success
    assert_select ".scratch-earning-rules article", count: 2 do |articles|
      by_title = articles.index_by { |article| article.at_css("h2").text }
      assert_select by_title.fetch("Login and restricted question"), "li", count: 1, text: /First login of the day/
      assert_select by_title.fetch("Accessible question campaign"), "li", count: 1, text: /Answer a selected question/
    end
  end

  test "scratch and win suggests a single actionable assignment and prioritizes a ready scratch card" do
    travel_to @day.in_time_zone(Rewards::ZONE) + 12.hours do
      assignment, = make_assignment
      campaign = make_campaign(triggers: { "assignment_start" => { "limit" => "day" } }, assignment_ids: [ assignment.id ])
      sign_in @user

      get participant_portal_rewards_path
      start_path = start_participant_portal_assignment_path(assignment, date: @day)
      assert_select "form[action=?] button.scratch-hero-link", start_path, text: "Start #{assignment.title}"
      assert_select ".scratch-hero-link", count: 1

      post start_path
      assert_redirected_to take_assignment_participant_portal_assignment_path(assignment, date: @day)
      RewardEventJob.perform_now(@student.id)
      card = Rewards::Card.find_by!(campaign: campaign)
      get participant_portal_rewards_path
      assert_select "a.scratch-hero-link", text: "Scratch a card"
      post participant_portal_reveal_reward_card_path(card, format: :json)
      assert_response :success
      get participant_portal_rewards_path
      assert_select "a.scratch-hero-link", text: "How to earn"

      other_assignment, = make_assignment
      make_campaign(triggers: { "assignment_submit" => { "limit" => "day" } }, assignment_ids: [ assignment.id, other_assignment.id ])
      get participant_portal_rewards_path
      assert_select "a.scratch-hero-link", text: "How to earn"
    end
  end

  test "participant cannot read or reveal another wallet and guardian student view is blocked" do
    campaign = make_campaign(triggers: { "first_login" => { "limit" => "day" } })
    Rewards::CaptureEvent.login(@user)
    RewardEventJob.perform_now(@student.id)
    card = Rewards::Card.find_by!(campaign: campaign)
    guardian_user = users(:one)
    guardian = participants(:one)
    guardian_user.update_columns(role: User.roles.fetch("participant"))
    guardian.update_columns(participant_type: "guardian", institute_id: @institute.id)
    guardian_user.update_columns(institute_id: @institute.id)
    @student.update_columns(participant_type: "student")
    GuardianStudentLink.create!(guardian_participant: guardian, student_participant: @student)

    sign_in guardian_user
    get participant_portal_available_rewards_path
    assert_response :success
    assert_nil response.parsed_body.fetch("card_id")
    get participant_portal_rewards_path(open_card: card.id)
    assert_select "[data-scratch-card-open-ticket-value]", count: 0
    post participant_portal_reveal_reward_card_path(card, format: :json)
    assert_response :not_found
    sign_in guardian_user
    post participant_portal_reveal_reward_card_path(card), headers: { "Accept" => "text/vnd.turbo-stream.html" }
    assert_response :not_found
    sign_in guardian_user
    post participant_portal_switch_to_student_view_path(@student)
    assert_redirected_to participant_portal_root_path
    get participant_portal_rewards_path
    assert_response :forbidden
    get participant_portal_available_rewards_path
    assert_response :forbidden
    post participant_portal_reveal_reward_card_path(card, format: :json)
    assert_response :forbidden
    post participant_portal_reveal_reward_card_path(card), headers: { "Accept" => "text/vnd.turbo-stream.html" }
    assert_response :forbidden
    assert_nil card.reload.scratched_at
  end

  private

  def make_campaign(triggers:, assignment_ids: [], kind: "money", amount: 12_050, **attributes)
    version = cash_model(@admin, budget: 121)
    institute = Institute.find(attributes.fetch(:institute_ids, [ @institute.id ]).first)
    assignment_ids = [ reward_assignment(@student, @day).id ] if assignment_ids.empty? && institute == @institute
    campaign = Rewards::Campaign.new
    defaults = { name: "Scratch test campaign", status: "active", rules: "Earn through eligible activity.", description: "",
      starts_on: @day, ends_on: @day + 7, institute_ids: [ @institute.id ], assignment_ids: assignment_ids,
      model_version_id: version.id, triggers: triggers }
    campaign.save_version!(defaults.merge(attributes), actor: @admin)
    set_reserved_prize(campaign, @student, kind, amount, category: "Private award")
    campaign
  end

  def make_assignment
    question = @institute.questions.create!(title: "Complete today's activity?", question_type: "short_answer", required: true, active: true)
    assignment = @institute.assignments.create!(title: "Rewards assignment", start_date: @day - 1, end_date: @day + 7,
      assignment_type: "individual", active: true)
    assignment.assignment_participants.create!(participant: @student)
    assignment.assignment_questions.create!(question: question, order_number: 1)
    [ assignment, question ]
  end
end
