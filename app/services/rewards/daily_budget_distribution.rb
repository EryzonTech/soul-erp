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

      @days.each do |day, distribution, members|
        distribution.outcomes_for(members).each_slice(1_000) do |batch|
          batch.each { |entry| entry[:earning_day] = day }
          yield batch
        end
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

      # All linked assignments run through the campaign end. Membership can grow at each start date.
      starts = @roster.assignments.pluck(:start_date).map(&:to_date).uniq
      days = []
      population = nil
      members = nil
      (first..last).each do |date|
        day = @version.earning_day(date)
        model = models.fetch(@version.selected_model_id(date))
        if date == first || starts.include?(date)
          members = @roster.members(on: date) if @reserve
          population = @reserve ? members.size : @roster.count(on: date)
        end

        budget = split.amount_for(day) || @version.daily_budgets.fetch(@version.schedule_key(date))
        distribution = BudgetDistribution.new(model, budget_rupees: budget, population: population)
        unless distribution.valid?
          distribution.errors.each { |key, message| @errors[key] = "#{date} (#{model.name}): #{message}" }
          return
        end

        @days << [ day, distribution, members ] if @reserve
        days << distribution.summary.slice("population", "cash_winners", "coin_recipients", "better_luck", "allocated_rupees")
          .merge("date" => date.iso8601, "model" => model.name, "model_version_id" => model.id)
      end
      allocated = days.sum { |row| row.fetch("allocated_rupees") }
      raise "Daily budget allocation mismatch" unless allocated == total

      @summary = {
        "population" => population,
        "allocated_rupees" => allocated,
        "model_allocations" => split.model_allocations,
        "days" => days
      }
    end
  end
end
