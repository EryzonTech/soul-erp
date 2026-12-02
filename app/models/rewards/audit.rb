module Rewards
  class Audit < ApplicationRecord
    self.table_name = "reward_audits"

    def self.record!(actor:, subject:, action:, details: {})
      create!(actor_id: actor.id, subject_type: subject.class.name, subject_id: subject.id, action: action, details: details)
    end

    def readonly?
      persisted?
    end
  end
end
