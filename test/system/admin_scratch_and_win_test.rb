require "application_system_test_case"

class AdminScratchAndWinTest < ApplicationSystemTestCase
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

  test "campaign setup separates draft and activation and keeps advanced settings available" do
    visit new_admin_rewards_campaign_path
    assert_selector "h2", text: "Who can earn cards"
    assert_selector "h2", text: "How participants earn a card"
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

  test "reward model editor totals probabilities as values change" do
    visit new_admin_rewards_model_path
    assert_selector ".reward-probability-total[data-complete='true']", text: "100% of 100%"
    fill_in "Probability (%)", with: "75"
    assert_selector ".reward-probability-total[data-complete='false']", text: "75% of 100%"
    click_button "Add outcome"
    find_all("[data-rewards-model-target='probability']").last.set("25")
    assert_selector ".reward-probability-total[data-complete='true']", text: "100% of 100%"
  end
end
