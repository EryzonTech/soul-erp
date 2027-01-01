module Rewards
  class BudgetPlan < ApplicationRecord
    self.table_name = "reward_budget_plans"

    belongs_to :campaign, class_name: "Rewards::Campaign", inverse_of: :budget_plan
    belongs_to :campaign_version, class_name: "Rewards::CampaignVersion"
    has_many :entries, class_name: "Rewards::BudgetEntry", inverse_of: :budget_plan

    def self.reserve!(version, distribution, roster = nil)
      plan = create!(campaign_id: version.campaign_id, campaign_version: version, summary: distribution.summary)
      if distribution.respond_to?(:each_batch)
        distribution.each_batch { |rows| plan.entries.insert_all!(rows) }
      else
        distribution.outcomes_for(roster).each_slice(1_000) { |rows| plan.entries.insert_all!(rows) }
      end
      plan
    end
  end
end
