module Rewards
  class DailyBudgetDistribution
    attr_reader :summary, :errors

    def initialize(version, roster:, reserve: false)
      @version = version
      @roster = roster
      @reserve = reserve
      @days = []
      @errors = {}
      calculate
    end

    def valid?
      errors.empty?
    end

    def each_batch
      raise ArgumentError, "Daily reservations require a valid roster" unless @reserve && valid?

      @days.each do |scoped|
        scoped.each_batch { |batch| yield batch }
      end
    end

    private

    def calculate
      first = @version.starts_on
      last = @version.ends_on
      unless first && last && last >= first
        @errors[:ends_on] = "Choose a valid earning window to preview the daily schedule."
        return
      end
      split = @version.budget_split || ModelBudgetSplit.new(@version)
      if split.errors.any?
        @errors[:daily_budgets] = split.errors.join(" ")
        return
      end
      total = split.total || @version.scheduled_total
      unless total&.between?(1, CampaignVersion::MAX_BUDGET_RUPEES)
        @errors[:daily_budgets] = "Select a model and enter a positive whole-rupee budget for every earning day."
        return
      end

      models = ModelVersion.includes(:model).where(id: @version.calendar.values.uniq).index_by(&:id)
      slots = (1..((last - first).to_i + 1)).map(&:to_s)
      if slots.any? { |slot| @version.calendar[slot].blank? || !models.key?(@version.calendar[slot]) }
        @errors[:calendar] = "Choose a budgeted reward model for each day."
        return
      end
      unless models.values.all? { |model| model.model.distribution == "budgeted" }
        @errors[:calendar] = "Choose a budgeted reward model for each day."
        return
      end

      days = []
      population = 0
      split_by = Array(@version.budget_allocations&.dig("split_by")).map(&:to_s)
      daily_map = @version.budget_allocations&.dig("daily")
      daily_map = {} unless daily_map.is_a?(Hash)
      (first..last).each do |date|
        day = @version.earning_day(date)
        model = models.fetch(@version.selected_model_id(date))
        budget = split.amount_for(day) || @version.daily_budgets.fetch(@version.schedule_key(date))
        day_allocations = daily_map[day.to_s]
        day_allocations = {} unless day_allocations.is_a?(Hash)
        day_overrides = day_allocations.merge("split_by" => split_by)
        scoped = ScopedBudgetDistribution.new(@version, roster: @roster, model_version: model,
          total_budget: budget, earning_day: day, date: date, reserve: @reserve, overrides: day_overrides)
        unless scoped.valid?
          scoped.errors.each do |key, message|
            error_key = @errors.key?(key) ? :"#{key}_day_#{day}" : key
            @errors[error_key] = "#{date} (#{model.name}): #{message}"
          end
        end

        @days << scoped if @reserve && scoped.valid?
        summary_data = scoped.summary || {
          "population" => 0, "cash_winners" => 0, "coin_recipients" => 0,
          "better_luck" => 0, "allocated_rupees" => 0
        }
        population = summary_data.fetch("population") if scoped.valid?
        active_groups = split_by.map { |mode| "#{mode}s" }
        has_custom = active_groups.any? { |group| day_allocations[group].present? }
        days << summary_data.slice("population", "cash_winners", "coin_recipients", "better_luck",
          "allocated_rupees", "institutes", "flat_assignments", "flat_sections")
          .merge("date" => date.iso8601, "earning_day" => day, "budget_rupees" => budget,
            "model" => model.name, "model_version_id" => model.id, "has_custom_split" => has_custom,
            "has_error" => !scoped.valid?, "error_messages" => scoped.errors.values)
      end
      allocated = valid? ? days.sum { |row| row.fetch("allocated_rupees") } : total
      raise "Daily budget allocation mismatch" if valid? && allocated != total

      @summary = {
        "population" => population,
        "allocated_rupees" => allocated,
        "model_allocations" => split.model_allocations,
        "days" => days
      }
    end
  end
end
