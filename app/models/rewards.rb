module Rewards
  ZONE = ActiveSupport::TimeZone["Asia/Kolkata"]
  CURRENCIES = %w[money coins].freeze
  OUTCOME_TYPES = (CURRENCIES + %w[better_luck]).freeze
  MAX_REWARD = 1_000_000_000
  BASIS_POINTS = 10_000

  def self.display_name(user)
    [ user&.first_name, user&.last_name ].compact_blank.join(" ").presence || "Participant"
  end
end
