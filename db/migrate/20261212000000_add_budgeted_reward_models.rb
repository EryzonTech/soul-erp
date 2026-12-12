class AddBudgetedRewardModels < ActiveRecord::Migration[8.0]
  def change
    add_column :reward_models, :distribution, :string, default: "probability", null: false
    remove_index :reward_models, :template_code
    add_index :reward_models, [ :distribution, :template_code ], unique: true
    add_check_constraint :reward_models, "distribution IN ('probability', 'budgeted')", name: "reward_models_valid_distribution"

    add_column :reward_model_versions, :winning_share, :integer
    add_column :reward_model_versions, :coin_share, :integer
    add_column :reward_model_versions, :coin_amount, :bigint
    add_column :reward_campaign_versions, :budget_rupees, :bigint
    add_check_constraint :reward_campaign_versions, "budget_rupees > 0", name: "reward_campaign_versions_positive_budget"

    create_table :reward_budget_plans do |t|
      t.references :campaign, null: false, index: { unique: true }, foreign_key: { to_table: :reward_campaigns }
      t.references :campaign_version, null: false, foreign_key: { to_table: :reward_campaign_versions }
      t.jsonb :summary, null: false
    end

    create_table :reward_budget_entries do |t|
      t.references :budget_plan, null: false, index: false, foreign_key: { to_table: :reward_budget_plans }
      t.bigint :participant_id, null: false
      t.bigint :institute_id, null: false
      t.string :outcome_type, null: false
      t.string :category
      t.bigint :amount, null: false
      t.references :first_card, foreign_key: { to_table: :reward_cards }, index: { unique: true }
      t.index [ :budget_plan_id, :participant_id ], unique: true
    end
    add_check_constraint :reward_budget_entries,
      "(outcome_type = 'better_luck' AND amount = 0) OR (outcome_type IN ('money', 'coins') AND amount > 0)",
      name: "reward_budget_entries_valid_outcome"
  end
end
