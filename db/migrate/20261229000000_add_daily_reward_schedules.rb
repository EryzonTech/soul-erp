class AddDailyRewardSchedules < ActiveRecord::Migration[8.0]
  def up
    add_column :reward_campaign_versions, :daily_schedule, :boolean, null: false, default: false
    add_column :reward_campaign_versions, :daily_budgets, :jsonb, null: false, default: {}
    # Day zero preserves the single reservation for existing campaigns.
    add_column :reward_budget_entries, :earning_day, :integer, null: false, default: 0
    add_index :reward_budget_entries, %i[budget_plan_id participant_id earning_day],
      unique: true, name: "reward_budget_entries_by_day"
    remove_index :reward_budget_entries, %i[budget_plan_id participant_id]
  end

  def down
    if select_value("SELECT 1 FROM reward_campaign_versions WHERE daily_schedule LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "Daily reward schedules are in use"
    end

    add_index :reward_budget_entries, %i[budget_plan_id participant_id], unique: true
    remove_index :reward_budget_entries, name: "reward_budget_entries_by_day"
    remove_column :reward_budget_entries, :earning_day
    remove_column :reward_campaign_versions, :daily_budgets
    remove_column :reward_campaign_versions, :daily_schedule
  end
end
