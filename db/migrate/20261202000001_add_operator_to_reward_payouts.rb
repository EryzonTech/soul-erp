class AddOperatorToRewardPayouts < ActiveRecord::Migration[8.0]
  def change
    add_column :reward_payouts, :operator_id, :bigint
  end
end
