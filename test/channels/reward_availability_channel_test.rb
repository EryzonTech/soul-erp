require "test_helper"

class RewardAvailabilityChannelTest < ActionCable::Channel::TestCase
  setup do
    institutes(:two).update_columns(active: true)
  end

  test "uses the authenticated participant and institute instead of subscription parameters" do
    participant = participants(:two)
    stub_connection current_user: users(:two), viewing_student?: false

    subscribe participant_id: participants(:one).id, institute_id: institutes(:one).id

    assert subscription.confirmed?
    assert_equal [ Rewards::Availability.stream(participant.id, participant.institute_id) ], subscription.streams
  end

  test "blocks student-view and nonparticipants from reward streams" do
    stub_connection current_user: users(:two), viewing_student?: true
    subscribe
    assert subscription.rejected?

    stub_connection current_user: users(:master_admin), viewing_student?: false
    subscribe
    assert subscription.rejected?
  end
end
