require "test_helper"

module Rewards
  class ModelBudgetSplitTest < ActiveSupport::TestCase
    setup do
      @admin = users(:master_admin)
      @institute = institutes(:two)
      @institute.update_columns(active: true)
      @first = ZONE.today
      assignment = @institute.assignments.create!(title: "Daily", start_date: @first - 1, end_date: @first + 60,
        assignment_type: "individual", active: true)
      assignment.assignment_participants.create!(participant: participants(:two))
      @a = model(1000)
      @config = { name: "Split", description: "", rules: "", status: "active", daily_schedule: true,
        model_version_id: @a.id, starts_on: @first, ends_on: @first + 1, assignment_ids: [ assignment.id ],
        institute_ids: [ @institute.id ], triggers: { "first_login" => { "limit" => "day" } } }
    end

    test "each campaign has its own cap and ignores forged amounts" do
      2.times do
        campaign = Campaign.new
        version = campaign.save_version!(@config.merge(budget_rupees: 5000, daily_budgets: { "1" => 3000, "2" => 2000 }), actor: @admin)
        assert_equal 1000, version.budget_rupees
        assert_equal({ "1" => 500, "2" => 500 }, version.daily_budgets)
        assert_equal [ 50000, 50000 ], campaign.budget_plan.entries.order(:earning_day).pluck(:amount)
      end
    end

    test "the first occurrences receive remainder rupees across repeated four-week cycles" do
      b = model(701)
      campaign = Campaign.new
      version = campaign.save_version!(@config.merge(ends_on: @first + 30, calendar: { "2" => b.id }), actor: @admin)
      assert_equal 1000, version.budget_rupees
      days = campaign.budget_plan.summary.fetch("days")
      assert_equal [ 33, 32 ], days.values_at(1, 29).pluck("allocated_rupees")
      assert_equal 935, days.select { |d| d["model_version_id"] == @a.id }.sum { |d| d["allocated_rupees"] }
      assert_equal 100000, campaign.budget_plan.entries.sum(:amount)
    end

    test "the 14 day preview reconciles with all reserved amounts including remainder rupees" do
      main = model(967)
      alternate = model(100)
      campaign = Campaign.new
      version = campaign.save_version!(@config.merge(ends_on: @first + 13, model_version_id: main.id,
        calendar: { "14" => alternate.id }, budget_overrides: { "14" => 100 }), actor: @admin)
      amounts = [ 67 ] * 9 + [ 66 ] * 4 + [ 100 ]
      assert_equal amounts, campaign.budget_plan.summary.fetch("days").pluck("allocated_rupees")
      assert_equal amounts.map { |amount| amount * 100 }, campaign.budget_plan.entries.order(:earning_day).pluck(:amount)
      assert_equal 967, campaign.budget_plan.summary.fetch("allocated_rupees")
      assert_equal 967, version.budget_rupees
    end

    test "a second version cannot multiply a model budget and underfunding cannot reserve a plan" do
      other = model(900, @a.model)
      tiny = model(1)
      assert_no_difference "BudgetPlan.count" do
        [ { calendar: { "2" => other.id } }, { model_version_id: tiny.id } ].each do |change|
          assert_raises(ActiveRecord::RecordInvalid) { Campaign.new.save_version!(@config.merge(change), actor: @admin) }
        end
      end
    end

    test "a new cap supersedes the old version for new allocations but keeps existing reservations" do
      campaign = Campaign.new
      original = campaign.save_version!(@config, actor: @admin)
      model(700, @a.model)
      assert_raises(ActiveRecord::RecordInvalid) { Campaign.new.save_version!(@config, actor: @admin) }
      attrs = original.attributes.slice(*CampaignVersion::CONFIG_ATTRIBUTES)
      revised = campaign.save_version!(attrs.merge("name" => "Updated"), actor: @admin, expected_version_id: original.id)
      assert_equal 1000, revised.budget_rupees
      assert_equal 2, campaign.budget_plan.entries.count
    end

    test "custom budgets repeat by calendar slot and the other dates share one pool" do
      special = model(600)
      campaign = Campaign.new
      version = campaign.save_version!(@config.merge(ends_on: @first + 30, calendar: { "2" => special.id },
        budget_overrides: { "2" => 210 }), actor: @admin)
      assert_equal 1000, version.budget_rupees
      assert_equal [ 20, 210, 20, 210 ], campaign.budget_plan.summary.fetch("days").values_at(0, 1, 28, 29).pluck("allocated_rupees")
      assert_equal 100000, campaign.budget_plan.entries.sum(:amount)
    end

    test "custom amounts cannot overdraw or leave an unassigned balance" do
      [ { "1" => 1000 }, { "1" => 12, "2" => 600 }, { "1" => -1 }, { "3" => 20 } ].each do |amounts|
        assert_raises(ActiveRecord::RecordInvalid) do
          Campaign.new.save_version!(@config.merge(budget_overrides: amounts), actor: @admin)
        end
      end
    end

    private

    def model(amount, record = Model.new(distribution: "budgeted"))
      record.save_version!(name: "Model #{amount}", status: "active", description: "", actor: @admin,
        expected_version_id: record.current_version&.id, budget_rupees: amount, winning_share: 10000, coin_share: 0,
        outcomes: [ { "category" => "Prize", "winner_share" => 10000, "budget_share" => 10000 } ])
    end
  end
end
