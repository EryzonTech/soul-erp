module Rewards
  class Event < ApplicationRecord
    self.table_name = "reward_events"

    scope :pending, -> { where(processed_at: nil) }
  end
end
