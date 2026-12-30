module Rewards
  # Custom amounts repeat with their calendar slot. The campaign has one cash
  # pool, including when a different model supplies a day's prize tiers.
  class ModelBudgetSplit
    attr_reader :errors, :total, :amounts, :fixed_total, :open_days, :base, :extra

    def initialize(version, reserved: nil)
      @errors = []
      @amounts = {}
      @fixed = {}
      @positions = {}
      @total = version.model_version&.budget_rupees
      @automatic = @total.present?
      return unless automatic? && version.daily_schedule?
      return unless version.starts_on && version.ends_on && version.ends_on >= version.starts_on

      if reserved
        @total = reserved.budget_rupees
        @amounts = reserved.daily_budgets
        return
      end

      duration = (version.ends_on - version.starts_on).to_i + 1
      slots = (1..[ duration, 28 ].min).to_a
      ids = slots.map { |slot| version.selected_model_id(version.starts_on + slot - 1) }
      models = ModelVersion.where(id: ids + [ version.model_version_id ]).index_by(&:id)
      if ids.any? { |id| !models.key?(id) }
        @errors << "Choose an available reward model for each day."
        return
      end
      if models.values.map(&:model_id).uniq.size != models.size
        @errors << "Use only one version of each reward model in the schedule."
        return
      end

      @fixed = version.budget_overrides
      keys = slots.map(&:to_s)
      if @fixed.any? { |key, value| !keys.include?(key) || !value.is_a?(Integer) || !value.between?(1, CampaignVersion::MAX_BUDGET_RUPEES) }
        @errors << "Enter positive whole rupees for earning days within the schedule."
        return
      end

      @fixed_total = 0
      @open_days = 0
      slots.each do |slot|
        occurrences = 1 + (duration - slot) / 28
        if @fixed.key?(slot.to_s)
          @fixed_total += @fixed.fetch(slot.to_s) * occurrences
        else
          @positions[slot] = @positions.size
          @open_days += occurrences
        end
      end

      remaining = total - fixed_total
      if remaining.negative?
        @errors << "Fixed amounts exceed the campaign budget by ₹#{-remaining}. Reduce or reset a fixed amount."
      elsif remaining < open_days
        @errors << "Reduce custom amounts to leave at least ₹1 for each automatic day."
      elsif open_days.zero? && remaining.positive?
        @errors << "Assign the remaining ₹#{remaining} or clear a day to split it automatically."
      else
        @base, @extra = open_days.zero? ? [ 0, 0 ] : remaining.divmod(open_days)
        slots.each { |slot| @amounts[slot.to_s] = amount_for(slot) }
      end
    end

    def automatic?
      @automatic
    end

    def amount_for(day)
      cycle, slot = (day - 1).divmod(28)
      @fixed.fetch((slot + 1).to_s) do
        index = cycle * @positions.size + @positions.fetch(slot + 1)
        base + (index < extra ? 1 : 0)
      end
    end
  end
end
