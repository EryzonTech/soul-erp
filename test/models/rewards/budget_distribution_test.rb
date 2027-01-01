require "test_helper"

module Rewards
  class BudgetDistributionTest < ActiveSupport::TestCase
    setup do
      TemplateModels.install!(actor: users(:master_admin))
    end

    test "each BeYa preset allocates the entire sample budget across total-population winners" do
      expected = {
        "A" => [ 60, [ 2, 8, 10, 20, 20 ], [ 700, 150, 70, 50, 30 ] ],
        "B" => [ 70, [ 2, 10, 14, 20, 24 ], [ 550, 200, 100, 80, 70 ] ],
        "C" => [ 80, [ 2, 12, 16, 24, 26 ], [ 450, 200, 150, 100, 100 ] ],
        "D" => [ 90, [ 2, 14, 20, 26, 28 ], [ 350, 200, 180, 140, 130 ] ],
        "E" => [ 120, [ 2, 18, 30, 34, 36 ], [ 250, 200, 200, 180, 170 ] ],
        "F" => [ 140, [ 2, 20, 36, 40, 42 ], [ 200, 180, 200, 210, 210 ] ],
        "G" => [ 180, [ 2, 28, 44, 52, 54 ], [ 120, 180, 200, 250, 250 ] ]
      }
      expected.each do |code, (eligible, winners, allocations)|
        distribution = calculate(code)
        assert distribution.valid?, distribution.errors.inspect
        summary = distribution.summary
        assert_equal eligible, summary["eligible_count"], code
        assert_equal winners, summary["tiers"].pluck("winners"), code
        assert_equal allocations, summary["tiers"].pluck("allocation"), code
        assert_equal 1_000, summary["allocated_rupees"], code
        cash = outcomes(distribution).select { |row| row[:outcome_type] == "money" }
        assert_equal winners.sum, cash.size, code
        assert_equal 100_000, cash.sum { |row| row[:amount] }, code
      end
    end

    test "G splits whole-rupee prizes and applies coins only to the outside group" do
      model = Model.budgeted.find_by!(template_code: "G")
      original = model.current_version
      version = model.save_version!(name: "G with coins", description: "", status: "active", actor: users(:master_admin),
        expected_version_id: original.id, outcomes: original.outcomes, winning_share: original.winning_share, coin_share: 500, coin_amount: 5)
      distribution = BudgetDistribution.new(version, budget_rupees: 1_000, population: 200)
      rows = outcomes(distribution)
      assert_equal({ "money" => 114, "coins" => 10, "better_luck" => 76 }, rows.pluck(:outcome_type).tally)
      assert_equal 50, rows.select { |row| row[:outcome_type] == "coins" }.sum { |row| row[:amount] }
      assert_equal({ 700 => 20, 800 => 5 }, rows.select { |row| row[:category] == "Major" }.pluck(:amount).tally)
      assert_equal({ 600 => 31, 700 => 2 }, rows.select { |row| row[:category] == "Standard" }.pluck(:amount).tally)
      assert_equal({ 800 => 29, 900 => 2 }, rows.select { |row| row[:category] == "Entry" }.pluck(:amount).tally)
      assert_equal({ 1000 => 14, 1100 => 10 }, rows.select { |row| row[:category] == "Small" }.pluck(:amount).tally)
      assert_equal 200, rows.pluck(:participant_id).uniq.size
      assert_equal 1_237, calculate("G", budget: 1_237).summary["allocated_rupees"]
    end

    test "model A with 100 participants awards exactly 30 cash winners matching 1, 4, 5, 10, 10" do
      distribution = calculate("A", population: 100)
      assert distribution.valid?, distribution.errors.inspect
      assert_equal 30, distribution.summary["cash_winners"]
      assert_equal [ 1, 4, 5, 10, 10 ], distribution.summary["tiers"].pluck("winners")
      assert_equal 70, distribution.summary["better_luck"]
    end

    test "better_luck_share and tier winner shares must total 100% and cash pool" do
      version = Model.budgeted.find_by!(template_code: "A").current_version.dup
      version.assign_attributes(winning_share: 3000, coin_share: 2000, better_luck_share: 5000, coin_amount: 1)
      assert version.valid?, version.errors.full_messages.inspect

      version.better_luck_share = 4000
      assert_not version.valid?
      assert_includes version.errors[:better_luck_share].join, "100%"

      version.better_luck_share = 5000
      version.outcomes = version.outcomes.map { |row| row.merge("winner_share" => 100) }
      assert_not version.valid?
      assert_includes version.errors[:outcomes].join, "cash pool"
    end

    test "cash and coins use the whole roster and reserve disjoint groups" do
      version = Model.budgeted.find_by!(template_code: "A").current_version.dup
      version.assign_attributes(coin_share: 5000, coin_amount: 5, outcomes: [ { "category" => "Prize", "winner_share" => 10000, "budget_share" => 10000 } ])
      assert version.valid?, version.errors.full_messages.inspect
      split = BudgetDistribution.new(version, budget_rupees: 1000, population: 100)
      assert_equal [ 30, 50, 20, 250 ], split.summary.values_at("cash_winners", "coin_recipients", "better_luck", "total_coins")
      version.coin_share = 7000
      assert_equal 70, version.coin_recipient_count(99, 29)
      assert_equal [ 30, 70, 0 ], BudgetDistribution.new(version, budget_rupees: 1000, population: 100)
        .summary.values_at("cash_winners", "coin_recipients", "better_luck")
      version.coin_share = 7001
      assert_not version.valid?
      assert_includes version.errors[:coin_share].join, "70%"
    end

    test "existing versions keep their outside-pool calculation and edit as a share of everyone" do
      prior = Model.budgeted.find_by!(template_code: "A").current_version.dup
      prior.assign_attributes(coin_share_of_total: false, coin_share: 5000, coin_amount: 5)
      assert_equal 3500, prior.participant_coin_share
      assert_equal 35, BudgetDistribution.new(prior, budget_rupees: 1000, population: 100).summary.fetch("coin_recipients")
    end

    test "empty tiers redistribute proportionally and infeasible allocations are rejected" do
      distribution = calculate("A", population: 80)
      assert_equal [ 824, 0, 82, 59, 35 ], distribution.summary["tiers"].pluck("allocation")
      assert_equal 1_000, distribution.summary["allocated_rupees"]
      assert calculate("A", population: 1).errors.key?(:assignment_ids)
      assert calculate("A", budget: 1).errors.key?(:budget_rupees)
    end

    test "fractional tier allocation ties favor tier order" do
      model = Model.new(distribution: "budgeted").save_version!(name: "Two equal tiers", status: "active", description: "",
        winning_share: 10_000, coin_share: 0, actor: users(:master_admin), outcomes: [
          { "category" => "First", "winner_share" => 5_000, "budget_share" => 5_000 },
          { "category" => "Second", "winner_share" => 10_000, "budget_share" => 5_000 }
        ])
      distribution = BudgetDistribution.new(model, budget_rupees: 3, population: 2)
      assert_equal [ 2, 1 ], distribution.summary["tiers"].pluck("allocation")
    end

    private

    def calculate(code, budget: 1_000, population: 200)
      version = Model.budgeted.find_by!(template_code: code).current_version
      BudgetDistribution.new(version, budget_rupees: budget, population: population)
    end

    def outcomes(distribution)
      distribution.outcomes_for((1..200).map { |id| [ id, 1 ] })
    end
  end
end
