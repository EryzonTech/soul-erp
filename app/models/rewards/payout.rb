module Rewards
  class Payout < ApplicationRecord
    self.table_name = "reward_payouts"

    OPEN_STATUSES = %w[pending on_hold].freeze

    belongs_to :wallet, class_name: "Rewards::Wallet", inverse_of: :payouts
    has_many :allocations, class_name: "Rewards::PayoutAllocation", inverse_of: :payout

    scope :open, -> { where(status: OPEN_STATUSES) }

    validates :status, inclusion: { in: %w[pending on_hold paid cancelled] }
    validates :reference, length: { maximum: 120 }
    validates :remarks, length: { maximum: 2_000 }

    def self.active_operators
      User.where(role: :master_admin).active.kept
    end

    def current_operator_id
      operator_id || reserved_by_id
    end

    def open?
      OPEN_STATUSES.include?(status)
    end
  end
end
