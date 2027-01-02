class AddBudgetToRewardModelVersions < ActiveRecord::Migration[8.0]
  def change
    add_column :reward_model_versions, :budget_rupees, :bigint
    add_check_constraint :reward_model_versions, "budget_rupees > 0", name: "reward_model_versions_positive_budget"
  end
end
