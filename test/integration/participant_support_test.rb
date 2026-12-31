require "test_helper"
require_relative "../participant_support_setup"
require_relative "../reward_test_support"

class ParticipantSupportTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include ParticipantSupportSetup
  include RewardTestSupport

  setup do
    @institute = create_institute("South")
    @other = create_institute("North")
    @master = create_user(:master_admin, "Master")
    @admin = create_user(:institute_admin, "Admin", @institute)
    @participant = create_student(@institute, "Asha")
    @user = @participant.user
    @master_path = admin_login_as_participant_path(@institute, @participant)
    @institute_path = login_as_institute_admin_participant_path(@participant)
  end

  test "master visits as the participant, keeps admin identity and returns to the filtered list" do
    sign_in @master
    get admin_institute_participants_path(@institute, status: "approved")
    assert_select "form[action=?] button", @master_path + "?status=approved", text: /Login as Participant/
    assert_no_difference [ "Rewards::Event.count", "Rewards::Card.count", "@user.reload.sign_in_count" ] do
      post @master_path, params: { status: "approved" }
      assert_redirected_to participant_portal_root_path
      follow_redirect!
      assert_response :success
      assert_select "h4", text: /Welcome, Asha/
      assert_select ".student-view-banner", text: /Read-only.*Asha Rao.*School South/m
      assert_select "button", text: /Return to Admin/
      assert_select "meta[name='turbo-cache-control'][content='no-cache']"
      assert_includes response.headers["Cache-Control"], "no-store"
      assert_select "form[action*='/start']", count: 0
    end
    visit = ParticipantSupportSession.last
    assert_equal [ @master.id, @participant.id, @institute.id ], [ visit.admin_id, visit.participant_id, visit.institute_id ]
    assert_in_delta 30.minutes, visit.expires_at - visit.created_at, 2.seconds
    delete participant_portal_impersonation_path
    assert_redirected_to admin_institute_participants_path(@institute, status: "approved")
    assert_equal "returned", visit.reload.end_reason
    assert visit.ended_at?
    follow_redirect!
    assert_response :success
    get participant_portal_root_path
    assert_redirected_to root_path
  end

  test "institute admin returns to the same filtered list or participant detail" do
    sign_in @admin
    filters = { search: "Asha", page: "1", per_page: "20", participant_types: [ "student" ] }
    get institute_admin_participants_path(filters)
    assert_select "button", text: /Login as Participant/
    post @institute_path, params: filters
    assert_redirected_to participant_portal_root_path
    delete participant_portal_impersonation_path
    assert_redirected_to institute_admin_participants_path(filters)
    get institute_admin_participant_path(@participant)
    assert_select "button", text: /Login as Participant/
    post @institute_path, params: { origin: "detail" }
    delete participant_portal_impersonation_path
    assert_redirected_to institute_admin_participant_path(@participant)
  end

  test "master retains institute admin context and cannot stack visits" do
    sign_in @master
    post login_as_institute_admin_admin_institute_path(@institute)
    assert_redirected_to institute_admin_root_path
    assert_difference "ParticipantSupportSession.count", 1 do
      post @institute_path
      assert_redirected_to participant_portal_root_path
      post @institute_path
    end
    get participant_portal_root_path
    assert_response :success
    delete participant_portal_impersonation_path
    assert_redirected_to institute_admin_participants_path
    follow_redirect!
    assert_response :success
  end

  test "institute scoping, user role and view-only restrictions apply to direct requests" do
    sign_in @admin
    assert_no_difference "ParticipantSupportSession.count" do
      post login_as_institute_admin_participant_path(create_student(@other, "Nila")), params: { institute_id: @other.id }
      assert_response :forbidden
      post @master_path
      assert_redirected_to root_path
      @admin.update_columns(view_only: true)
      get institute_admin_participants_path
      assert_select "button", text: /Login as Participant/, count: 0
      post @institute_path
      assert_redirected_to institute_admin_root_path
      sign_out @admin
      sign_in @user
      post @master_path
      assert_redirected_to root_path
    end
  end

  test "ineligible and mismatched targets are refused" do
    sign_in @master
    assert_no_difference "ParticipantSupportSession.count" do
      post admin_login_as_participant_path(@other, @participant)
      assert_response :forbidden
      @user.update_columns(role: :trainer)
      post @master_path
      assert_response :forbidden
      @user.update_columns(role: :participant, institute_id: @other.id)
      post @master_path
      assert_response :forbidden
      @user.update_columns(institute_id: @institute.id)
      @user.update_columns(active: false)
      post @master_path
      assert_response :forbidden
      @user.update_columns(active: true, deleted_at: Time.current)
      post @master_path
      assert_response :forbidden
      @user.update_columns(deleted_at: nil)
      @participant.update_columns(status: :suspended)
      post @master_path
      assert_response :forbidden
      @participant.update_columns(status: :active, deleted_at: Time.current)
      post @master_path
      assert_response :forbidden
    end
  end

  test "read-only access permits portal pages and denies direct write and take requests" do
    sign_in @admin
    post @institute_path
    %w[profile assignments questions responses analytics certificates rewards training_programs].each do |page|
      get "/participant_portal/#{page}"
      assert_response :success, page
      assert_select ".student-view-banner", text: /Asha Rao/
      assert_select "form[action*='/start'], form[action*='/reveal'], a[href$='/new']", count: 0
    end
    assert_no_difference [ "Question.count", "AssignmentResponse.count", "Rewards::Event.count" ] do
      get "/participant_portal/assignments/1/take_assignment"
      assert_response :forbidden
      get new_participant_portal_question_path
      assert_response :forbidden
      post participant_portal_questions_path
      assert_response :forbidden
      post start_participant_portal_assignment_path(1)
      assert_response :forbidden
      post submit_participant_portal_assignment_path(1)
      assert_response :forbidden
      post participant_portal_training_program_feedbacks_path(1)
      assert_response :forbidden
      post participant_portal_reveal_reward_card_path(1)
      assert_response :forbidden
      delete participant_portal_assignment_path(1)
      assert_response :forbidden
    end
  end

  test "employee pages only display the selected participant's records" do
    @participant.update_columns(participant_type: "employee")
    peer = create_student(@institute, "Nila")
    other = create_student(@other, "Kiran")
    own_question = @participant.custom_questions.create!(title: "My reflection", institute: @institute, question_type: "short_answer")
    peer_question = peer.custom_questions.create!(title: "Peer reflection", institute: @institute, question_type: "short_answer")
    other_assignment = reward_assignment(other, Date.current)

    sign_in @admin
    post @institute_path
    get participant_portal_question_path(own_question)
    assert_response :success
    assert_select "h4", text: "My reflection"
    assert_select "a[href$='/edit']", count: 0
    get participant_portal_question_path(peer_question)
    assert_redirected_to participant_portal_questions_path
    get participant_portal_assignment_path(other_assignment)
    assert_redirected_to participant_portal_assignments_path
    get participant_portal_assignments_path
    assert_not_includes response.body, other_assignment.title
    @admin.update_columns(institute_id: @other.id)
    get participant_portal_root_path
    assert_redirected_to root_path
    assert_equal "revoked", ParticipantSupportSession.last.end_reason
  end

  test "guardian support cannot switch students and regular guardian access still works" do
    @participant.update_columns(participant_type: "guardian")
    student = create_student(@institute, "Nila")
    @participant.student_participants << student
    sign_in @admin
    post @institute_path
    get participant_portal_root_path
    assert_select "form[action*='student_view']", count: 0
    post participant_portal_switch_to_student_view_path(student)
    assert_response :forbidden
    delete participant_portal_impersonation_path
    sign_out @admin
    sign_in @user
    post participant_portal_switch_to_student_view_path(student)
    assert_redirected_to participant_portal_root_path
    follow_redirect!
    assert_select ".student-view-banner", text: /Guardian view/
    delete participant_portal_return_to_guardian_view_path
    follow_redirect!
    assert_select ".student-view-banner", count: 0
  end

  test "expiry, participant suspension and admin revocation terminate access" do
    sign_in @admin
    post @institute_path
    travel 31.minutes do
      get participant_portal_root_path
      assert_redirected_to root_path
      assert_equal "expired", ParticipantSupportSession.last.end_reason
    end
    post @institute_path
    @participant.update_columns(status: :suspended)
    get participant_portal_root_path
    assert_redirected_to root_path
    assert_equal "revoked", ParticipantSupportSession.last.end_reason
    @participant.update_columns(status: :active)
    post @institute_path
    @admin.update_columns(view_only: true)
    get participant_portal_profile_path
    assert_redirected_to root_path
    assert_equal "revoked", ParticipantSupportSession.last.end_reason
  end

  test "support cannot reveal a real reward or start its associated assignment" do
    day = Rewards::ZONE.today
    assignment = reward_assignment(@participant, day)
    campaign = Rewards::Campaign.new
    campaign.save_version!({ name: "Support campaign", status: "active", rules: "Login", description: "",
      starts_on: day, ends_on: day + 7, institute_ids: [ @institute.id ], assignment_ids: [ assignment.id ],
      model_version_id: cash_model(@master, budget: 121).id, triggers: { "first_login" => { "limit" => "day" } } }, actor: @master)
    set_reserved_prize(campaign, @participant, "money", 12_050, category: "Private prize")
    Rewards::CaptureEvent.login(@user)
    RewardEventJob.perform_now(@participant.id)
    card = Rewards::Card.find_by!(campaign: campaign)
    sign_in @admin
    post @institute_path
    get participant_portal_root_path
    assert_select "form[action*='/start']", count: 0
    get participant_portal_rewards_path(open_card: card.id)
    assert_response :success
    assert_select ".scratch-ticket", text: /Unrevealed/
    assert_select "dialog, form[action*='/reveal']", count: 0
    assert_not_includes response.body, "Private prize"
    post participant_portal_reveal_reward_card_path(card)
    assert_response :forbidden
    post start_participant_portal_assignment_path(assignment)
    assert_response :forbidden
    assert_nil card.reload.scratched_at
    assert_empty card.wallet.ledger_entries
    delete participant_portal_impersonation_path
    sign_out @admin
    sign_in @user
    get participant_portal_rewards_path
    assert_select "button", text: "Reveal reward"
  end

  test "logout closes the support record" do
    sign_in @admin
    post @institute_path
    delete destroy_user_session_path
    assert_redirected_to new_user_session_path
    assert_equal "logout", ParticipantSupportSession.last.end_reason
    get participant_portal_root_path
    assert_not response.successful?
  end
end
