class UseTotalParticipantShareForCoins < ActiveRecord::Migration[8.0]
  def change
    # Previously published versions calculate coins from participants outside the cash pool.
    add_column :reward_model_versions, :coin_share_of_total, :boolean, default: false, null: false
    change_column_default :reward_model_versions, :coin_share_of_total, from: false, to: true
  end
end
