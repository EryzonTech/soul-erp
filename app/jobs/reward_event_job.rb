class RewardEventJob < ApplicationJob
  queue_as :default
  retry_on ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, wait: :polynomially_long, attempts: 5

  def perform(participant_id = nil)
    if participant_id
      Rewards::IssueCards.new(participant_id).call
    else
      Rewards::Event.pending.group(:participant_id).order(Arel.sql("MIN(id)")).limit(500).pluck(:participant_id).each do |pending_id|
        self.class.perform_later(pending_id)
      end
    end
  rescue StandardError => e
    Rails.logger.error("Scratch & Win event processing failed participant_id=#{participant_id} error=#{e.class}")
    raise
  end
end
