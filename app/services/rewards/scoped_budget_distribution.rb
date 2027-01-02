module Rewards
  # Splits a budget using any combination of independent dimensions:
  #   - "institute": split per institute
  #   - "assignment": split per assignment (nested under institute if both on, flat if institute off)
  #   - "section": split per section (nested under parent if on, flat if neither on)
  #   - none: single global pooled draw
  # Every (institute, assignment, section) bucket runs its own independent BudgetDistribution draw.
  class ScopedBudgetDistribution
    VALID_MODES = %w[institute assignment section].freeze

    attr_reader :summary, :errors

    def initialize(version, roster:, model_version: nil, total_budget: nil, earning_day: 0, date: nil, reserve: false, overrides: nil)
      @version = version
      @roster = roster
      @model_version = model_version || version.model_version
      @total_budget = total_budget || version.budget_rupees
      @earning_day = earning_day
      @date = date
      @reserve = reserve
      @overrides = overrides.nil? ? (version.budget_allocations || {}) : overrides
      @split_by = Array(@overrides["split_by"]).map(&:to_s) & VALID_MODES
      @buckets = []
      @errors = {}
      calculate
    end

    def valid?
      errors.empty?
    end

    def each_batch
      raise ArgumentError, "Scoped reservations require a valid roster" unless @reserve && valid?

      @buckets.each do |assignment_id, section_id, distribution, members|
        distribution.outcomes_for(members).each_slice(1_000) do |batch|
          batch.each do |entry|
            entry[:earning_day] = @earning_day
            entry[:assignment_id] = assignment_id
            entry[:section_id] = section_id
          end
          yield batch
        end
      end
    end

    private

    def by_institute?
      @split_by.include?("institute")
    end

    def by_assignment?
      @split_by.include?("assignment")
    end

    def by_section?
      @split_by.include?("section")
    end

    def calculate
      unless @model_version
        @errors[:model_version] = "Choose a reward model to see the distribution."
        return
      end
      unless @total_budget.is_a?(Integer) && @total_budget.positive?
        @errors[:budget_rupees] = "Enter a positive whole-rupee budget."
        return
      end

      return calculate_global if @split_by.empty?

      if by_institute?
        calculate_by_institute
      elsif by_assignment?
        calculate_flat_assignments
      else
        calculate_flat_sections
      end
    end

    # Mode: [] (Global single pool)
    def calculate_global
      members = @roster.members(on: @date) if @reserve
      pop = @reserve ? members.size : @roster.count(on: @date)
      dist = BudgetDistribution.new(@model_version, budget_rupees: @total_budget, population: pop)
      unless dist.valid?
        dist.errors.each { |key, msg| @errors[key] = msg }
        return
      end

      @buckets << [ 0, 0, dist, members ] if @reserve
      @summary = dist.summary.merge("split_by" => [])
    end

    # Mode: includes "institute" (I, I+A, I+S, I+A+S)
    def calculate_by_institute
      institutes = Institute.where(id: @version.institute_ids).order(:name, :id).to_a
      if institutes.empty?
        @errors[:institute_ids] = "Select at least one institute to split the budget."
        return
      end

      all_by_inst = @roster.assignments_by_institute(on: @date)
      any_linked_by_inst = @version.live_assignments.pluck(:institute_id).tally
      active_institutes = if any_linked_by_inst.any?
        institutes.select { |inst| all_by_inst[inst.id].present? }
      else
        institutes
      end
      if active_institutes.empty?
        @errors[:assignment_ids] = "No selected assignments are active on #{@date || 'the campaign dates'}."
        return
      end

      inst_overrides = normalize_overrides(@overrides["institutes"], active_institutes.map(&:id))
      inst_allocations = split_pool(@total_budget, active_institutes.map(&:id), inst_overrides,
        error_key: :budget_rupees, scope_label: "Institute budgets", unit_label: "institute")
      unless valid?
        @summary = build_error_summary(active_institutes, all_by_inst, inst_overrides)
        return
      end

      inst_summaries = []
      unique_members = Set.new
      totals = { cash: 0, coins: 0, coin_amount: 0, better_luck: 0, allocated: 0, sections: 0, assignments: 0 }

      active_institutes.each do |institute|
        inst_budget, inst_is_override = inst_allocations.fetch(institute.id)
        inst_assignments = all_by_inst[institute.id] || []
        inst_row = build_institute_row(institute, inst_budget, inst_is_override, inst_assignments, unique_members)
        next unless inst_row

        inst_summaries << inst_row
        totals[:cash] += inst_row.fetch("cash_winners")
        totals[:coins] += inst_row.fetch("coin_recipients")
        totals[:coin_amount] += inst_row.fetch("total_coins")
        totals[:better_luck] += inst_row.fetch("better_luck")
        totals[:allocated] += inst_row.fetch("allocated_rupees")
        totals[:sections] += inst_row.fetch("sections_count")
        totals[:assignments] += inst_row.fetch("assignments").size
      end

      unless valid?
        @summary = build_error_summary(active_institutes, all_by_inst, inst_overrides)
        return
      end

      total_population = @reserve ? unique_members.size : inst_summaries.sum { |row| row.fetch("population") }
      @summary = {
        "split_by" => @split_by,
        "population" => total_population,
        "budget_rupees" => @total_budget,
        "allocated_rupees" => totals[:allocated],
        "cash_winners" => totals[:cash],
        "coin_recipients" => totals[:coins],
        "total_coins" => totals[:coin_amount],
        "better_luck" => totals[:better_luck],
        "assignments_count" => totals[:assignments],
        "sections_count" => totals[:sections],
        "institutes" => inst_summaries
      }
    end

    # Mode: A or A+S (NO institute dependency — flat across all assignments)
    def calculate_flat_assignments
      assignments = active_assignments_list
      if assignments.empty?
        @errors[:assignment_ids] = "Select at least one active assignment to split by assignment."
        return
      end

      inst_names = Institute.where(id: assignments.map(&:institute_id).uniq).pluck(:id, :name).to_h
      asgn_overrides = normalize_overrides(@overrides["assignments"], assignments.map(&:id))
      asgn_allocations = split_pool(@total_budget, assignments.map(&:id), asgn_overrides,
        error_key: :budget_rupees, scope_label: "Assignment budgets", unit_label: "assignment")
      unless valid?
        @summary = build_flat_error_summary(assignments: assignments, inst_names: inst_names)
        return
      end

      rows = []
      unique_members = Set.new
      totals = { cash: 0, coins: 0, coin_amount: 0, better_luck: 0, allocated: 0, sections: 0 }

      assignments.each do |assignment|
        a_budget, a_is_override = asgn_allocations.fetch(assignment.id)
        label = "#{inst_names[assignment.institute_id]}"
        a_row = build_assignment_row(label, assignment, a_budget, a_is_override, unique_members, Set.new)
        next unless a_row

        a_row["institute_name"] = label
        rows << a_row
        a_sum = a_row.fetch("summary")
        totals[:cash] += a_sum.fetch("cash_winners")
        totals[:coins] += a_sum.fetch("coin_recipients")
        totals[:coin_amount] += a_sum.fetch("total_coins")
        totals[:better_luck] += a_sum.fetch("better_luck")
        totals[:allocated] += a_sum.fetch("allocated_rupees")
        totals[:sections] += a_row.fetch("sections").size
      end

      unless valid?
        @summary = build_flat_error_summary(assignments: assignments, inst_names: inst_names)
        return
      end

      total_population = @reserve ? unique_members.size : @roster.count(on: @date)
      @summary = {
        "split_by" => @split_by,
        "population" => total_population,
        "budget_rupees" => @total_budget,
        "allocated_rupees" => totals[:allocated],
        "cash_winners" => totals[:cash],
        "coin_recipients" => totals[:coins],
        "total_coins" => totals[:coin_amount],
        "better_luck" => totals[:better_luck],
        "assignments_count" => rows.size,
        "sections_count" => totals[:sections],
        "flat_assignments" => rows
      }
    end

    # Mode: S only (NO institute or assignment dependency — flat across unique sections)
    def calculate_flat_sections
      assignments = active_assignments_list
      sections = unique_sections_for(assignments)
      if sections.empty?
        @errors[:assignment_ids] = "No sections found for the selected institutes and assignments."
        return
      end

      inst_names = Institute.where(id: sections.map(&:institute_id).uniq).pluck(:id, :name).to_h
      keys = sections.map { |sec| sec.id.to_s }
      sec_overrides = normalize_string_overrides(@overrides["sections"], keys)
      sec_allocations = split_pool(@total_budget, keys, sec_overrides,
        error_key: :budget_rupees, scope_label: "Section budgets", unit_label: "section")
      unless valid?
        @summary = build_flat_error_summary(sections: sections, inst_names: inst_names)
        return
      end

      rows = []
      unique_members = Set.new
      totals = { cash: 0, coins: 0, coin_amount: 0, better_luck: 0, allocated: 0 }

      sections.each do |section|
        key = section.id.to_s
        s_budget, s_is_override = sec_allocations.fetch(key)
        members = members_for_unique_section(section) if @reserve
        pop = @reserve ? members.size : count_for_unique_section(section)
        dist = BudgetDistribution.new(@model_version, budget_rupees: s_budget, population: pop)
        unless dist.valid?
          dist.errors.each { |k, msg| @errors[k] = "#{inst_names[section.institute_id]} – #{section.name}: #{msg}" }
          next
        end

        @buckets << [ 0, section.id, dist, members ] if @reserve
        unique_members.merge(members) if @reserve
        s = dist.summary
        totals[:cash] += s.fetch("cash_winners")
        totals[:coins] += s.fetch("coin_recipients")
        totals[:coin_amount] += s.fetch("total_coins")
        totals[:better_luck] += s.fetch("better_luck")
        totals[:allocated] += s.fetch("allocated_rupees")
        rows << {
          "section_id" => section.id,
          "key" => key,
          "name" => section.name,
          "institute_name" => inst_names[section.institute_id],
          "budget_rupees" => s_budget,
          "override" => s_is_override,
          "summary" => s
        }
      end

      unless valid?
        @summary = build_flat_error_summary(sections: sections, inst_names: inst_names)
        return
      end

      total_population = @reserve ? unique_members.size : rows.sum { |r| r.fetch("summary").fetch("population") }
      @summary = {
        "split_by" => @split_by,
        "population" => total_population,
        "budget_rupees" => @total_budget,
        "allocated_rupees" => totals[:allocated],
        "cash_winners" => totals[:cash],
        "coin_recipients" => totals[:coins],
        "total_coins" => totals[:coin_amount],
        "better_luck" => totals[:better_luck],
        "sections_count" => rows.size,
        "flat_sections" => rows
      }
    end

    def build_institute_row(institute, inst_budget, inst_is_override, inst_assignments, unique_members)
      # Mode: I+S (no assignment split)
      if !by_assignment? && by_section?
        sections = unique_sections_for(inst_assignments, institute_id: institute.id)
        if sections.any?
          return build_institute_sections_row(institute, inst_budget, inst_is_override, sections, unique_members)
        end
      end

      # Mode: I only, or institute with no assignments
      if !by_assignment? || inst_assignments.empty?
        members = if @reserve
          inst_assignments.empty? ? @roster.members_for_institute(institute.id) : members_for_institute_assignments(institute.id, inst_assignments)
        end
        pop = if @reserve
          members.size
        else
          inst_assignments.empty? ? @roster.count_for_institute(institute.id) : @roster.count_for_institute_assignments(institute.id, inst_assignments, on: @date)
        end
        dist = BudgetDistribution.new(@model_version, budget_rupees: inst_budget, population: pop)
        unless dist.valid?
          dist.errors.each { |key, msg| @errors[key] = "#{institute.name}: #{msg}" }
          return nil
        end

        @buckets << [ 0, 0, dist, members ] if @reserve
        unique_members.merge(members) if @reserve
        s = dist.summary
        return {
          "institute_id" => institute.id, "name" => institute.name,
          "budget_rupees" => inst_budget, "override" => inst_is_override,
          "population" => pop, "cash_winners" => s.fetch("cash_winners"),
          "coin_recipients" => s.fetch("coin_recipients"), "total_coins" => s.fetch("total_coins"),
          "better_luck" => s.fetch("better_luck"), "allocated_rupees" => s.fetch("allocated_rupees"),
          "sections_count" => 0, "assignments" => [], "sections" => []
        }
      end

      # Mode: I+A or I+A+S
      asgn_overrides = normalize_overrides(@overrides["assignments"], inst_assignments.map(&:id))
      asgn_allocations = split_pool(inst_budget, inst_assignments.map(&:id), asgn_overrides,
        error_key: :budget_rupees, scope_label: "#{institute.name} assignment budgets", unit_label: "assignment")
      return nil unless asgn_allocations

      assignment_summaries = []
      inst_population = Set.new
      totals = { cash: 0, coins: 0, coin_amount: 0, better_luck: 0, allocated: 0, sections: 0 }

      inst_assignments.each do |assignment|
        a_budget, a_is_override = asgn_allocations.fetch(assignment.id)
        a_row = build_assignment_row(institute.name, assignment, a_budget, a_is_override, unique_members, inst_population)
        next unless a_row

        assignment_summaries << a_row
        a_sum = a_row.fetch("summary")
        totals[:cash] += a_sum.fetch("cash_winners")
        totals[:coins] += a_sum.fetch("coin_recipients")
        totals[:coin_amount] += a_sum.fetch("total_coins")
        totals[:better_luck] += a_sum.fetch("better_luck")
        totals[:allocated] += a_sum.fetch("allocated_rupees")
        totals[:sections] += a_row.fetch("sections").size
      end

      pop = @reserve ? inst_population.size : @roster.count_for_institute_assignments(institute.id, inst_assignments, on: @date)
      {
        "institute_id" => institute.id, "name" => institute.name,
        "budget_rupees" => inst_budget, "override" => inst_is_override,
        "population" => pop, "cash_winners" => totals[:cash],
        "coin_recipients" => totals[:coins], "total_coins" => totals[:coin_amount],
        "better_luck" => totals[:better_luck], "allocated_rupees" => totals[:allocated],
        "sections_count" => totals[:sections], "assignments" => assignment_summaries, "sections" => []
      }
    end

    def build_institute_sections_row(institute, inst_budget, inst_is_override, sections, unique_members)
      keys = sections.map { |sec| sec.id.to_s }
      sec_overrides = normalize_string_overrides(@overrides["sections"], keys)
      sec_allocations = split_pool(inst_budget, keys, sec_overrides,
        error_key: :budget_rupees, scope_label: "#{institute.name} section budgets", unit_label: "section")
      return nil unless sec_allocations

      section_summaries = []
      inst_population = Set.new
      totals = { cash: 0, coins: 0, coin_amount: 0, better_luck: 0, allocated: 0 }

      sections.each do |section|
        key = section.id.to_s
        s_budget, s_is_override = sec_allocations.fetch(key)
        members = members_for_unique_section(section) if @reserve
        pop = @reserve ? members.size : count_for_unique_section(section)
        dist = BudgetDistribution.new(@model_version, budget_rupees: s_budget, population: pop)
        unless dist.valid?
          dist.errors.each { |k, msg| @errors[k] = "#{institute.name} – #{section.name}: #{msg}" }
          next
        end

        @buckets << [ 0, section.id, dist, members ] if @reserve
        if @reserve
          unique_members.merge(members)
          inst_population.merge(members)
        end
        s = dist.summary
        totals[:cash] += s.fetch("cash_winners")
        totals[:coins] += s.fetch("coin_recipients")
        totals[:coin_amount] += s.fetch("total_coins")
        totals[:better_luck] += s.fetch("better_luck")
        totals[:allocated] += s.fetch("allocated_rupees")
        section_summaries << {
          "section_id" => section.id, "key" => key, "name" => section.name,
          "budget_rupees" => s_budget, "override" => s_is_override, "summary" => s
        }
      end

      pop = @reserve ? inst_population.size : section_summaries.sum { |s| s.fetch("summary").fetch("population") }
      {
        "institute_id" => institute.id, "name" => institute.name,
        "budget_rupees" => inst_budget, "override" => inst_is_override,
        "population" => pop, "cash_winners" => totals[:cash],
        "coin_recipients" => totals[:coins], "total_coins" => totals[:coin_amount],
        "better_luck" => totals[:better_luck], "allocated_rupees" => totals[:allocated],
        "sections_count" => section_summaries.size, "assignments" => [], "sections" => section_summaries
      }
    end

    def build_assignment_row(inst_name, assignment, a_budget, a_is_override, unique_members, inst_population)
      sections = by_section? ? @roster.sections_for_assignment(assignment) : []
      if sections.any?
        keys = sections.map { |sec| "#{assignment.id}:#{sec.id}" }
        sec_overrides = normalize_string_overrides(@overrides["sections"], keys)
        sec_allocations = split_pool(a_budget, keys, sec_overrides,
          error_key: :budget_rupees, scope_label: "#{inst_name} – #{assignment.title} section budgets", unit_label: "section")
        return nil unless sec_allocations

        section_summaries = []
        totals = { pop: 0, cash: 0, coins: 0, coin_amount: 0, better_luck: 0, allocated: 0 }

        sections.each do |section|
          key = "#{assignment.id}:#{section.id}"
          s_budget, s_is_override = sec_allocations.fetch(key)
          members = @roster.members_for_section(assignment, section, on: @date) if @reserve
          pop = @reserve ? members.size : @roster.count_for_section(assignment, section, on: @date)
          dist = BudgetDistribution.new(@model_version, budget_rupees: s_budget, population: pop)
          unless dist.valid?
            dist.errors.each { |k, msg| @errors[k] = "#{inst_name} – #{assignment.title} – #{section.name}: #{msg}" }
            next
          end

          @buckets << [ assignment.id, section.id, dist, members ] if @reserve
          if @reserve
            unique_members.merge(members)
            inst_population.merge(members)
          end
          s = dist.summary
          totals[:pop] += pop
          totals[:cash] += s.fetch("cash_winners")
          totals[:coins] += s.fetch("coin_recipients")
          totals[:coin_amount] += s.fetch("total_coins")
          totals[:better_luck] += s.fetch("better_luck")
          totals[:allocated] += s.fetch("allocated_rupees")
          section_summaries << {
            "section_id" => section.id, "key" => key, "name" => section.name,
            "budget_rupees" => s_budget, "override" => s_is_override, "summary" => s
          }
        end

        return {
          "assignment_id" => assignment.id, "title" => assignment.title,
          "assignment_type" => assignment.assignment_type,
          "budget_rupees" => a_budget, "override" => a_is_override,
          "summary" => {
            "population" => totals[:pop], "cash_winners" => totals[:cash],
            "coin_recipients" => totals[:coins], "total_coins" => totals[:coin_amount],
            "better_luck" => totals[:better_luck], "allocated_rupees" => totals[:allocated]
          },
          "sections" => section_summaries
        }
      end

      members = @roster.members_for_assignment(assignment, on: @date) if @reserve
      pop = @reserve ? members.size : @roster.count_for_assignment(assignment, on: @date)
      dist = BudgetDistribution.new(@model_version, budget_rupees: a_budget, population: pop)
      unless dist.valid?
        dist.errors.each { |k, msg| @errors[k] = "#{inst_name} – #{assignment.title}: #{msg}" }
        return nil
      end

      @buckets << [ assignment.id, 0, dist, members ] if @reserve
      if @reserve
        unique_members.merge(members)
        inst_population.merge(members)
      end
      {
        "assignment_id" => assignment.id, "title" => assignment.title,
        "assignment_type" => assignment.assignment_type,
        "budget_rupees" => a_budget, "override" => a_is_override,
        "summary" => dist.summary, "sections" => []
      }
    end

    def active_assignments_list
      scope = @roster.assignments
      scope = scope.where("assignments.start_date < ?", @date.next_day) if @date
      scope.includes(:sections).order(:institute_id, :title, :id).to_a
    end

    def unique_sections_for(assignments, institute_id: nil)
      sec_map = {}
      assignments.each do |assignment|
        @roster.sections_for_assignment(assignment).each { |sec| sec_map[sec.id] = sec }
      end
      if sec_map.empty? && @version.assignment_ids.empty?
        scope = if institute_id
          Section.active.where(institute_id: institute_id)
        else
          Section.active.where(institute_id: @version.institute_ids)
        end
        scope = scope.where(id: @version.section_ids) if @version.section_ids.present?
        scope.order(:institute_id, :name, :id).each { |sec| sec_map[sec.id] = sec }
      end
      sec_map.values.sort_by { |sec| [ sec.institute_id, sec.name.to_s.downcase, sec.id ] }
    end

    def members_for_unique_section(section)
      @roster.members_in_section(section, on: @date)
    end

    def count_for_unique_section(section)
      @roster.count_in_section(section, on: @date)
    end

    def members_for_institute_assignments(institute_id, inst_assignments)
      seen = Set.new
      result = []
      inst_assignments.each do |assignment|
        @roster.members_for_assignment(assignment, on: @date).each do |member|
          result << member if seen.add?(member)
        end
      end
      result
    end

    def build_error_summary(active_institutes, all_by_inst, inst_overrides)
      zero_sum = { "population" => 0, "cash_winners" => 0, "coin_recipients" => 0, "total_coins" => 0, "better_luck" => 0, "allocated_rupees" => 0 }
      sec_raw = @overrides["sections"].is_a?(Hash) ? @overrides["sections"] : {}
      inst_rows = active_institutes.map do |institute|
        inst_assignments = all_by_inst[institute.id] || []
        asgn_overrides = normalize_overrides(@overrides["assignments"], inst_assignments.map(&:id))
        asgn_rows = by_assignment? ? inst_assignments.map do |assignment|
          sections = by_section? ? @roster.sections_for_assignment(assignment) : []
          sec_rows = sections.map do |section|
            key = "#{assignment.id}:#{section.id}"
            s_val = safe_override_value(sec_raw[key])
            { "section_id" => section.id, "key" => key, "name" => section.name, "budget_rupees" => s_val, "override" => sec_raw[key].present?, "summary" => zero_sum }
          end
          a_val = asgn_overrides[assignment.id].is_a?(Integer) ? asgn_overrides[assignment.id] : nil
          { "assignment_id" => assignment.id, "title" => assignment.title, "assignment_type" => assignment.assignment_type, "budget_rupees" => a_val, "override" => asgn_overrides.key?(assignment.id), "summary" => zero_sum, "sections" => sec_rows }
        end : []
        inst_secs = (!by_assignment? && by_section?) ? unique_sections_for(inst_assignments, institute_id: institute.id).map do |sec|
          key = sec.id.to_s
          { "section_id" => sec.id, "key" => key, "name" => sec.name, "budget_rupees" => safe_override_value(sec_raw[key]), "override" => sec_raw[key].present?, "summary" => zero_sum }
        end : []
        i_val = inst_overrides[institute.id].is_a?(Integer) ? inst_overrides[institute.id] : nil
        {
          "institute_id" => institute.id, "name" => institute.name,
          "budget_rupees" => i_val, "override" => inst_overrides.key?(institute.id),
          "population" => 0, "cash_winners" => 0, "coin_recipients" => 0, "total_coins" => 0,
          "better_luck" => 0, "allocated_rupees" => 0,
          "sections_count" => asgn_rows.sum { |a| a["sections"].size } + inst_secs.size,
          "assignments" => asgn_rows, "sections" => inst_secs
        }
      end
      {
        "split_by" => @split_by, "population" => 0, "budget_rupees" => @total_budget, "allocated_rupees" => 0,
        "cash_winners" => 0, "coin_recipients" => 0, "total_coins" => 0, "better_luck" => 0,
        "assignments_count" => inst_rows.sum { |i| i["assignments"].size },
        "sections_count" => inst_rows.sum { |i| i["sections_count"] }, "institutes" => inst_rows
      }
    end

    def build_flat_error_summary(inst_names:, assignments: nil, sections: nil)
      zero_sum = { "population" => 0, "cash_winners" => 0, "coin_recipients" => 0, "total_coins" => 0, "better_luck" => 0, "allocated_rupees" => 0 }
      sec_raw = @overrides["sections"].is_a?(Hash) ? @overrides["sections"] : {}
      base = {
        "split_by" => @split_by, "population" => 0, "budget_rupees" => @total_budget, "allocated_rupees" => 0,
        "cash_winners" => 0, "coin_recipients" => 0, "total_coins" => 0, "better_luck" => 0
      }
      if assignments
        asgn_overrides = normalize_overrides(@overrides["assignments"], assignments.map(&:id))
        rows = assignments.map do |assignment|
          secs = by_section? ? @roster.sections_for_assignment(assignment).map do |sec|
            key = "#{assignment.id}:#{sec.id}"
            { "section_id" => sec.id, "key" => key, "name" => sec.name, "budget_rupees" => safe_override_value(sec_raw[key]), "override" => sec_raw[key].present?, "summary" => zero_sum }
          end : []
          a_val = asgn_overrides[assignment.id].is_a?(Integer) ? asgn_overrides[assignment.id] : nil
          { "assignment_id" => assignment.id, "title" => assignment.title, "institute_name" => inst_names[assignment.institute_id],
            "assignment_type" => assignment.assignment_type, "budget_rupees" => a_val, "override" => asgn_overrides.key?(assignment.id),
            "summary" => zero_sum, "sections" => secs }
        end
        base.merge("assignments_count" => rows.size, "sections_count" => rows.sum { |r| r["sections"].size }, "flat_assignments" => rows)
      else
        rows = sections.map do |sec|
          key = sec.id.to_s
          { "section_id" => sec.id, "key" => key, "name" => sec.name, "institute_name" => inst_names[sec.institute_id],
            "budget_rupees" => safe_override_value(sec_raw[key]), "override" => sec_raw[key].present?, "summary" => zero_sum }
        end
        base.merge("sections_count" => rows.size, "flat_sections" => rows)
      end
    end

    def safe_override_value(val)
      return val if val.is_a?(Integer)

      val.to_s.match?(/\A\d{1,19}\z/) ? val.to_i : nil
    end

    def normalize_overrides(raw, allowed_ids)
      return {} unless raw.is_a?(Hash)

      allowed = allowed_ids.to_set(&:to_s)
      raw.each_with_object({}) do |(key, value), map|
        next unless allowed.include?(key.to_s) && value.present?

        parsed = value.is_a?(Integer) ? value : (value.to_s.match?(/\A\d{1,19}\z/) ? value.to_i : value)
        map[key.to_i] = parsed
      end
    end

    def normalize_string_overrides(raw, allowed_keys)
      return {} unless raw.is_a?(Hash)

      allowed = allowed_keys.to_set
      raw.each_with_object({}) do |(key, value), map|
        next unless allowed.include?(key.to_s) && value.present?

        parsed = value.is_a?(Integer) ? value : (value.to_s.match?(/\A\d{1,19}\z/) ? value.to_i : value)
        map[key.to_s] = parsed
      end
    end

    def split_pool(total, ids, overrides, error_key:, scope_label:, unit_label:)
      invalid = overrides.values.any? { |val| !val.is_a?(Integer) || !val.between?(1, CampaignVersion::MAX_BUDGET_RUPEES) }
      if invalid
        @errors[error_key] = "#{scope_label} must be whole rupees greater than ₹0."
        return nil
      end

      fixed_ids, open_ids = ids.partition { |id| overrides.key?(id) }
      fixed_total = fixed_ids.sum { |id| overrides.fetch(id) }
      remaining = total - fixed_total

      if remaining.negative?
        @errors[error_key] = "#{scope_label} (₹#{fixed_total}) exceed the available ₹#{total} by ₹#{-remaining}. Reduce a fixed amount."
        return nil
      end
      if open_ids.any? && remaining < open_ids.size
        @errors[error_key] = "#{scope_label} must leave at least ₹1 for each Auto #{unit_label}."
        return nil
      end
      if open_ids.empty? && remaining.positive?
        @errors[error_key] = "#{scope_label} (₹#{fixed_total}) leave ₹#{remaining} unallocated out of ₹#{total}. Clear one row to Auto or adjust amounts."
        return nil
      end

      result = {}
      fixed_ids.each { |id| result[id] = [ overrides.fetch(id), true ] }
      if open_ids.any?
        base, extra = remaining.divmod(open_ids.size)
        open_ids.each_with_index do |id, idx|
          result[id] = [ base + (idx < extra ? 1 : 0), false ]
        end
      end
      result
    end
  end
end
