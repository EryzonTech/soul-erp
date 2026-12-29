module Rewards
  # The calendar repeats every 28 days. Only the model order repeats, never its funding.
  class ModelBudgetSplit
    attr_reader :rows, :errors, :total, :amounts

    def initialize(version)
      @rows = []
      @errors = []
      @amounts = {}
      @slots = {}
      @total = 0
      return unless version.budgeted?

      @automatic = version.model_version.budget_rupees.present?
      return unless version.daily_schedule? && version.starts_on && version.ends_on && version.ends_on >= version.starts_on

      duration = (version.ends_on - version.starts_on).to_i + 1
      groups = (1..[ duration, 28 ].min).group_by { |day| version.selected_model_id(version.starts_on + day - 1) }
      models = ModelVersion.where(id: groups.keys).index_by(&:id)
      @automatic ||= models.values.any?(&:budget_rupees)
      return unless automatic?

      if models.size != groups.size || models.values.any? { |model| model.budget_rupees.nil? }
        @errors << "Set a model budget for every scheduled model before combining them."
        return
      end
      if models.values.map(&:model_id).uniq.size != models.size
        @errors << "Use only one version of each reward model in the schedule."
        return
      end

      groups.each do |id, days|
        model = models.fetch(id)
        count = days.sum { |day| 1 + (duration - day) / 28 }
        base, extra = model.budget_rupees.divmod(count)
        @errors << "#{model.name} needs at least ₹#{count} for #{count} days." if base.zero?
        @total += model.budget_rupees
        @rows << { "name" => model.name, "days" => count, "budget" => model.budget_rupees, "base" => base, "extra" => extra }
        days.each_with_index do |day, index|
          @slots[day] = [ base, extra, days.size, index ]
          @amounts[day.to_s] = amount_for(day)
        end
      end
      @errors << "The combined model budgets exceed the campaign limit." if total > CampaignVersion::MAX_BUDGET_RUPEES
    end

    def automatic?
      @automatic
    end

    def amount_for(day)
      cycle, slot = (day - 1).divmod(28)
      base, extra, frequency, index = @slots.fetch(slot + 1)
      base + (cycle * frequency + index < extra ? 1 : 0)
    end
  end
end
