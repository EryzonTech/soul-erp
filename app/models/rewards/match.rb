module Rewards
  class Match < ApplicationRecord
    self.table_name = "reward_matches"

    belongs_to :event, class_name: "Rewards::Event"
    belongs_to :campaign_version, class_name: "Rewards::CampaignVersion"
    belongs_to :model_version, class_name: "Rewards::ModelVersion"
  end
end
