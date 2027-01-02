module Rewards
  # Splits each model's saved budget evenly across the earning days assigned to that model.
  # Models without a saved budget use the manual per-day rupee amount entered in daily_budgets.
  class ModelBudgetSplit
    attr_reader :errors, :total, :amounts, :model_allocations

    def initialize(version, reserved: nil)
      @errors = []
      @amounts = {}
      @day_amounts = {}
      @model_allocations = []
      @total = version.daily_schedule? ? nil : version.model_version&.budget_rupees
      @automatic = !version.daily_schedule? && @total.present?
      return unless version.daily_schedule?
      return unless version.starts_on && version.ends_on && version.ends_on >= version.starts_on

      if reserved
        @automatic = true
        @total = reserved.budget_rupees
        @amounts = reserved.daily_budgets
        return
      end

      duration = (version.ends_on - version.starts_on).to_i + 1
      days = (1..duration).to_a
      day_models = days.each_with_object({}) do |day, map|
        id = version.calendar[day.to_s]
        map[day] = id if id.present?
      end
      return if day_models.empty?

      models = ModelVersion.includes(:model).where(id: day_models.values.uniq).index_by(&:id)
      if day_models.values.any? { |id| !models.key?(id) }
        @errors << "Choose an available reward model for each day."
        return
      end

      days_by_model = Hash.new { |h, k| h[k] = [] }
      days.each do |day|
        model_id = day_models[day]
        days_by_model[model_id] << day if model_id
      end

      @fixed = version.budget_overrides
      active_keys = days.map(&:to_s)
      if @fixed.any? { |key, value| !active_keys.include?(key) || !value.is_a?(Integer) || !value.between?(1, CampaignVersion::MAX_BUDGET_RUPEES) }
        @errors << "Enter positive whole rupees for earning days within the schedule."
        return
      end

      days_by_model.each do |model_id, model_days|
        model = models.fetch(model_id)
        if model.budget_rupees.present?
          @automatic = true
          fixed_days, open_days = model_days.partition { |day| @fixed.key?(day.to_s) }
          fixed_total = fixed_days.sum { |day| @fixed.fetch(day.to_s) }
          remaining = model.budget_rupees - fixed_total

          if remaining.negative?
            @errors << "#{model.name}'s fixed amounts exceed its ₹#{model.budget_rupees} budget by ₹#{-remaining}. Reduce or reset a day."
            next
          elsif open_days.any? && remaining < open_days.size
            @errors << "#{model.name} needs at least ₹1 for each of its #{open_days.size} automatic days."
            next
          elsif open_days.empty? && remaining.positive?
            @errors << "#{model.name} has ₹#{remaining} unallocated. Reset a day or adjust fixed amounts to total ₹#{model.budget_rupees}."
            next
          end

          fixed_days.each do |day|
            amount = @fixed.fetch(day.to_s)
            @day_amounts[day] = amount
            @amounts[day.to_s] = amount
          end

          base, extra = open_days.empty? ? [ 0, 0 ] : remaining.divmod(open_days.size)
          open_days.each_with_index do |day, idx|
            amount = base + (idx < extra ? 1 : 0)
            @day_amounts[day] = amount
            @amounts[day.to_s] = amount
          end
          @model_allocations << {
            "name" => model.name, "version_id" => model.id, "budget" => model.budget_rupees,
            "days" => model_days.size, "open_days" => open_days.size, "fixed_total" => fixed_total,
            "base" => base, "extra" => extra, "manual" => false
          }
        else
          manual_total = model_days.sum { |day| version.daily_budgets[day.to_s].to_i }
          @model_allocations << {
            "name" => model.name, "version_id" => model.id, "budget" => manual_total,
            "days" => model_days.size, "open_days" => 0, "fixed_total" => 0,
            "base" => nil, "extra" => 0, "manual" => true
          }
        end
      end

      if @errors.empty? && day_models.size == days.size
        computed = days.map { |day| @day_amounts[day] || version.daily_budgets[day.to_s] }
        @total = computed.sum if computed.all? { |val| val.is_a?(Integer) && val.positive? }
      end
    end

    def automatic?
      @automatic
    end

    def amount_for(day)
      @day_amounts[day]
    end
  end
end
