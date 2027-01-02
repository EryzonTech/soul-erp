module Rewards
  class Setting < ApplicationRecord
    self.table_name = "reward_settings"

    THRESHOLD_KEY = "cash_threshold"
    DEFAULT_THRESHOLD = 10_000
    validates :amount, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: MAX_REWARD }

    def self.cash_threshold
      where(key: THRESHOLD_KEY).pick(:amount) || DEFAULT_THRESHOLD
    end

    def self.with_configuration_lock(**transaction_options)
      setting = find_by(key: THRESHOLD_KEY) || create_or_find_by!(key: THRESHOLD_KEY) { |row| row.amount = DEFAULT_THRESHOLD }
      setting.with_lock(**transaction_options) { yield setting }
    end

    def self.change_threshold!(amount, actor:)
      with_configuration_lock do |setting|
        previous = setting.amount
        setting.update!(amount: amount)
        Audit.record!(actor: actor, subject: setting, action: "update_threshold",
          details: { previous_amount: previous, amount: setting.amount })
      end
    end
  end
end
