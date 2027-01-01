class AddAssignmentBudgetSplitting < ActiveRecord::Migration[8.0]
  def change
    add_column :reward_budget_entries, :assignment_id, :bigint, default: 0, null: false

    remove_index :reward_budget_entries, name: "reward_budget_entries_by_day"
    add_index :reward_budget_entries,
      %i[budget_plan_id participant_id earning_day assignment_id],
      unique: true,
      name: "reward_budget_entries_by_day"

    add_column :reward_campaign_versions, :budget_allocations, :jsonb, default: {}, null: false
  end
end
