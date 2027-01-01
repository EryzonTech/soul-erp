require_relative "../../reward_test_support"

module Rewards
  class ScopedBudgetDistributionTest < ActiveSupport::TestCase
    include RewardTestSupport

    test "splits budget strictly per institute and per assignment with equal default" do
      admin = users(:master_admin)
      inst1 = institutes(:one)
      inst2 = institutes(:two)
      inst2.update_columns(active: true)
      today = ZONE.today

      model = cash_model(admin, name: "Split Model", budget_rupees: 2_000, winning_share: 10_000,
        outcomes: [ { "category" => "Prize", "winner_share" => 10_000, "budget_share" => 10_000 } ])

      p1 = participants(:one)
      p2 = participants(:two)
      a1 = reward_assignment(p1, today, title: "A1")
      a2 = reward_assignment(p1, today, title: "A2")
      b1 = reward_assignment(p2, today, title: "B1")

      version = CampaignVersion.new(
        name: "Multi Inst Campaign", status: "draft", description: "", rules: "",
        institute_ids: [ inst1.id, inst2.id ],
        assignment_ids: [ a1.id, a2.id, b1.id ],
        model_version_id: model.id, budget_rupees: 2_000,
        budget_allocations: { "split_by" => %w[institute assignment] },
        starts_on: today, ends_on: today,
        triggers: { "assignment_submit" => { "limit" => "assignment" } }
      )

      dist = ScopedBudgetDistribution.new(version, roster: AssignmentRoster.new(version), reserve: true)
      assert dist.valid?, dist.errors.inspect
      assert_equal 2_000, dist.summary["allocated_rupees"]
      assert_equal 2, dist.summary["institutes"].size

      inst_by_id = dist.summary["institutes"].index_by { |row| row["institute_id"] }
      assert_equal 1_000, inst_by_id[inst1.id]["budget_rupees"]
      assert_equal 1_000, inst_by_id[inst2.id]["budget_rupees"]
      assert_equal [ 500, 500 ], inst_by_id[inst1.id]["assignments"].pluck("budget_rupees")
      assert_equal [ 1_000 ], inst_by_id[inst2.id]["assignments"].pluck("budget_rupees")

      rows = []
      dist.each_batch { |batch| rows.concat(batch) }
      assert_equal 3, rows.size # p1 gets entry for A1 + entry for A2, p2 gets entry for B1
      assert_equal 50_000, rows.find { |r| r[:assignment_id] == a1.id && r[:institute_id] == inst1.id }[:amount]
      assert_equal 50_000, rows.find { |r| r[:assignment_id] == a2.id && r[:institute_id] == inst1.id }[:amount]
      assert_equal 100_000, rows.find { |r| r[:assignment_id] == b1.id && r[:institute_id] == inst2.id }[:amount]
    end

    test "supports manual institute and assignment overrides and rejects mismatches" do
      admin = users(:master_admin)
      inst1 = institutes(:one)
      inst2 = institutes(:two)
      inst2.update_columns(active: true)
      today = ZONE.today

      model = cash_model(admin, name: "Override Model", budget_rupees: 2_000, winning_share: 10_000,
        outcomes: [ { "category" => "Prize", "winner_share" => 10_000, "budget_share" => 10_000 } ])

      p1 = participants(:one)
      p2 = participants(:two)
      a1 = reward_assignment(p1, today, title: "A1")
      a2 = reward_assignment(p1, today, title: "A2")
      b1 = reward_assignment(p2, today, title: "B1")

      version = CampaignVersion.new(
        name: "Override Campaign", status: "draft", description: "", rules: "",
        institute_ids: [ inst1.id, inst2.id ],
        assignment_ids: [ a1.id, a2.id, b1.id ],
        model_version_id: model.id, budget_rupees: 2_000,
        budget_allocations: {
          "split_by" => %w[institute assignment],
          "institutes" => { inst1.id.to_s => 1_200, inst2.id.to_s => 800 },
          "assignments" => { a1.id.to_s => 900 }
        },
        starts_on: today, ends_on: today,
        triggers: { "assignment_submit" => { "limit" => "assignment" } }
      )

      dist = ScopedBudgetDistribution.new(version, roster: AssignmentRoster.new(version))
      assert dist.valid?, dist.errors.inspect
      inst_by_id = dist.summary["institutes"].index_by { |row| row["institute_id"] }
      assert_equal 1_200, inst_by_id[inst1.id]["budget_rupees"]
      assert_equal 800, inst_by_id[inst2.id]["budget_rupees"]
      a_by_id = inst_by_id[inst1.id]["assignments"].index_by { |row| row["assignment_id"] }
      assert_equal 900, a_by_id[a1.id]["budget_rupees"]
      assert_equal 300, a_by_id[a2.id]["budget_rupees"]

      version.budget_allocations = { "split_by" => %w[institute assignment], "institutes" => { inst1.id.to_s => 1_500, inst2.id.to_s => 800 } }
      bad = ScopedBudgetDistribution.new(version, roster: AssignmentRoster.new(version))
      assert_not bad.valid?
      assert_includes bad.errors[:budget_rupees].to_s, "exceed"
      assert bad.summary.key?("institutes")
    end

    test "splits section-based assignment budget independently across sections" do
      admin = users(:master_admin)
      inst = institutes(:one)
      sec1 = Section.create!(name: "Alpha", code: "ALPH#{rand(999)}", capacity: 30, institute: inst, status: :active)
      sec2 = Section.create!(name: "Beta", code: "BETA#{rand(999)}", capacity: 30, institute: inst, status: :active)
      today = ZONE.today

      p1 = User.create!(email: "alpha_#{rand(9999)}@example.test", username: "alpha_#{rand(9999)}",
        password: "Password123!", role: :participant, institute: inst, section: sec1, active: true,
        first_name: "A", last_name: "One", phone: "9#{rand(100_000_000..999_999_999)}")
      Participant.create!(user: p1, institute: inst, section: sec1, status: :active)

      p2 = User.create!(email: "beta_#{rand(9999)}@example.test", username: "beta_#{rand(9999)}",
        password: "Password123!", role: :participant, institute: inst, section: sec2, active: true,
        first_name: "B", last_name: "One", phone: "9#{rand(100_000_000..999_999_999)}")
      Participant.create!(user: p2, institute: inst, section: sec2, status: :active)

      asgn = Assignment.create!(title: "Sec Asgn", institute: inst, assignment_type: "section", active: true,
        start_date: today, end_date: today + 7, sections: [ sec1, sec2 ])
      model = cash_model(admin, name: "Sec Model", budget_rupees: 1_000, winning_share: 10_000,
        outcomes: [ { "category" => "Prize", "winner_share" => 10_000, "budget_share" => 10_000 } ])

      version = CampaignVersion.new(
        name: "Sec Campaign", status: "draft", description: "", rules: "",
        institute_ids: [ inst.id ], assignment_ids: [ asgn.id ],
        model_version_id: model.id, budget_rupees: 1_000,
        budget_allocations: { "split_by" => %w[institute assignment section], "sections" => { "#{asgn.id}:#{sec1.id}" => 700 } },
        starts_on: today, ends_on: today,
        triggers: { "assignment_submit" => { "limit" => "assignment" } }
      )

      dist = ScopedBudgetDistribution.new(version, roster: AssignmentRoster.new(version), reserve: true)
      assert dist.valid?, dist.errors.inspect

      rows = []
      dist.each_batch { |b| rows.concat(b) }
      assert_equal 70_000, rows.find { |r| r[:section_id] == sec1.id }[:amount]
      assert_equal 30_000, rows.find { |r| r[:section_id] == sec2.id }[:amount]
    end
  end
end
