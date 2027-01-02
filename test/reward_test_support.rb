module RewardTestSupport
  def cash_tier
    { "category" => "Prize", "winner_share" => 10_000, "budget_share" => 10_000 }
  end

  def cash_model(actor, name: "Reward", budget: 150)
    Rewards::Model.new.save_version!(name: name, status: "active", description: "", actor: actor,
      winning_share: 10_000, coin_share: 0, budget_rupees: budget, outcomes: [ cash_tier ])
  end

  def reward_assignment(participant, day)
    participant.institute.assignments.create!(title: "Reward roster", start_date: day - 2, end_date: day + 14,
      assignment_type: "individual", active: true).tap do |assignment|
      assignment.assignment_participants.create!(participant: participant)
    end
  end

  # Pin a specific reserved outcome for wallet and reveal tests.
  def set_reserved_prize(campaign, participant, kind, amount, category: nil)
    campaign.budget_plan.entries.where(participant_id: participant.id).update_all(outcome_type: kind, amount: amount, category: category)
  end
end
