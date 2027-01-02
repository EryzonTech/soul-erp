require "application_system_test_case"
require_relative "../participant_support_setup"

class ParticipantSupportBrowserTest < ApplicationSystemTestCase
  include ParticipantSupportSetup
  include Warden::Test::Helpers

  teardown do
    Warden.test_reset!
  end

  # Match the existing Chrome system tests. Close the driver before Capybara resets storage.
  def after_teardown
    page.driver.quit
    super
  end

  test "confirm and return from the master list and mobile institute detail" do
    institute = create_institute("South")
    student = create_student(institute, "Asha")
    login_as create_user(:master_admin, "Master"), scope: :user
    visit admin_institute_participants_path(institute)
    dismiss_confirm(/Asha Rao/) { click_button "Login as Participant" }
    assert_no_selector ".student-view-banner"
    accept_confirm(/Asha Rao/) { click_button "Login as Participant" }
    assert_selector ".student-view-banner", text: "Read-only"
    click_button "Return to Admin"
    assert_current_path admin_institute_participants_path(institute)
    logout(:user)
    login_as create_user(:institute_admin, "Admin", institute), scope: :user
    page.current_window.resize_to(390, 844)
    visit institute_admin_participant_path(student)
    accept_confirm(/Asha Rao/) { click_button "Login as Participant" }
    assert_selector ".student-view-banner", text: "Asha Rao"
    assert page.evaluate_script("document.querySelector('.banner-return-btn').getBoundingClientRect().right <= window.innerWidth")
    click_button "Return to Admin"
    assert_current_path institute_admin_participant_path(student)
    page.go_back
    assert_no_selector ".student-view-banner"
  end
end
