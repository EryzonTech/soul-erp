module Rewards
  class BudgetEntry < ApplicationRecord
    self.table_name = "reward_budget_entries"

    belongs_to :budget_plan, class_name: "Rewards::BudgetPlan", inverse_of: :entries
    belongs_to :first_card, class_name: "Rewards::Card", optional: true
    attr_readonly :budget_plan_id, :earning_day, :assignment_id, :section_id, :participant_id, :institute_id, :outcome_type, :category, :amount

    def card_outcome
      first_card_id ? { outcome_type: "better_luck", category: nil, amount: 0 } : { outcome_type: outcome_type, category: category, amount: amount }
    end
  end
end
