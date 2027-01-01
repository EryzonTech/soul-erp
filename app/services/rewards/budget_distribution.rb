module Rewards
  class BudgetDistribution
    attr_reader :summary, :errors

    def initialize(model, budget_rupees:, population:)
      @model = model
      @budget_rupees = budget_rupees
      @population = population
      @errors = {}
      calculate
    end

    def valid?
      errors.empty?
    end

    def outcomes_for(roster)
      raise ArgumentError, "Invalid reward allocation" unless valid? && roster.size == @population

      shuffled = roster.shuffle(random: SecureRandom)
      eligible_count = summary.fetch("eligible_count")
      cash_pool = shuffled.first(eligible_count)
      outside_pool = shuffled.drop(eligible_count)
      outcomes = summary.fetch("tiers").flat_map do |tier|
        winners = cash_pool.shift(tier.fetch("winners"))
        winners.each_with_index.map do |member, index|
          amount = tier.fetch("payout") + (index < tier.fetch("extra_winners") ? 1 : 0)
          outcome(member, "money", amount * 100, tier.fetch("category"))
        end
      end
      coin_recipients = outside_pool.shift(summary.fetch("coin_recipients"))
      outcomes.concat(coin_recipients.map { |member| outcome(member, "coins", @model.coin_amount) })
      outcomes.concat((cash_pool + outside_pool).map { |member| outcome(member, "better_luck", 0) })
    end

    private

    def calculate
      errors[:budget_rupees] = "Enter a positive whole-rupee budget." unless @budget_rupees.is_a?(Integer) && @budget_rupees.positive?
      errors[:assignment_ids] = "At least one eligible participant is required." unless @population.is_a?(Integer) && @population.positive?
      return unless valid?

      eligible = @population * @model.winning_share / BASIS_POINTS
      raw_tiers = @model.outcomes.map.with_index do |row, index|
        exact_winners, remainder = (@population * row.fetch("winner_share")).divmod(BASIS_POINTS)
        {
          index: index,
          remainder: remainder,
          tier: {
            "category" => row.fetch("category"), "budget_share" => row.fetch("budget_share"),
            "winners" => exact_winners, "allocation" => 0, "payout" => 0, "extra_winners" => 0
          }
        }
      end
      leftover = eligible - raw_tiers.sum { |item| item[:tier]["winners"] }
      if leftover.positive?
        raw_tiers.sort_by { |item| [ -item[:remainder], item[:index] ] }.first(leftover).each do |item|
          item[:tier]["winners"] += 1
        end
      elsif leftover.negative?
        raw_tiers.sort_by { |item| [ item[:remainder], -item[:index] ] }.first(-leftover).each do |item|
          item[:tier]["winners"] -= 1 if item[:tier]["winners"].positive?
        end
      end
      tiers = raw_tiers.map { |item| item[:tier] }
      winners = tiers.sum { |tier| tier.fetch("winners") }
      errors[:assignment_ids] = "The selected model needs more eligible participants to produce a cash winner." if winners.zero?
      allocate_cash(tiers) if winners.positive?
      coin_recipients = @model.coin_recipient_count(@population, eligible)
      @summary = {
        "population" => @population, "eligible_count" => eligible, "cash_winners" => winners,
        "outside_count" => @population - eligible, "coin_recipients" => coin_recipients,
        "coin_amount" => @model.coin_amount, "total_coins" => coin_recipients * @model.coin_amount.to_i,
        "better_luck" => @population - winners - coin_recipients, "budget_rupees" => @budget_rupees,
        "allocated_rupees" => tiers.sum { |tier| tier.fetch("allocation") }, "tiers" => tiers
      }
    end

    def allocate_cash(tiers)
      funded = tiers.select { |tier| tier.fetch("winners").positive? }
      total_share = funded.sum { |tier| tier.fetch("budget_share") }
      remainders = funded.map do |tier|
        allocation, remainder = (@budget_rupees * tier.fetch("budget_share")).divmod(total_share)
        tier["allocation"] = allocation
        remainder
      end
      leftover = @budget_rupees - funded.sum { |tier| tier.fetch("allocation") }
      remainders.each_index.sort_by { |index| [ -remainders[index], index ] }.first(leftover).each do |index|
        funded.fetch(index)["allocation"] += 1
      end

      funded.each do |tier|
        payout, extra_winners = tier.fetch("allocation").divmod(tier.fetch("winners"))
        tier.merge!("payout" => payout, "extra_winners" => extra_winners)
      end
      underfunded = funded.filter_map { |tier| tier.fetch("category") if tier.fetch("payout").zero? }
      if underfunded.any?
        errors[:budget_rupees] = "Increase the budget so each winner in #{underfunded.to_sentence} can receive at least ₹1."
      end
      if funded.any? { |tier| (tier.fetch("payout") + (tier.fetch("extra_winners").positive? ? 1 : 0)) * 100 > MAX_REWARD }
        errors[:budget_rupees] = "Reduce the budget so each cash prize is within the reward limit."
      end
    end

    def outcome(member, type, amount, category = nil)
      participant_id, institute_id = member
      { participant_id: participant_id, institute_id: institute_id, outcome_type: type, amount: amount, category: category }
    end
  end
end
