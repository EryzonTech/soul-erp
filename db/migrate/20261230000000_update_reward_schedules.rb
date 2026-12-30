class UpdateRewardSchedules < ActiveRecord::Migration[8.0]
  def change
    change_column_default :reward_models, :distribution, from: "probability", to: "budgeted"
    add_column :reward_campaign_versions, :budget_overrides, :jsonb, null: false, default: {}
  end
end
