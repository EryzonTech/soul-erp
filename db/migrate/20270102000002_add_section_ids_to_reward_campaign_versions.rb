class AddSectionIdsToRewardCampaignVersions < ActiveRecord::Migration[8.0]
  def change
    add_column :reward_campaign_versions, :section_ids, :bigint, default: [], null: false, array: true
  end
end
