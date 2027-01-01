module Rewards
  class CampaignVersion < ApplicationRecord
    self.table_name = "reward_campaign_versions"

    TRIGGERS = {
      "first_login" => "First login of the day",
      "timed_login" => "Login at or after the configured time",
      "assignment_start" => "Start an assignment",
      "assignment_submit" => "Submit an assignment",
      "selected_question" => "Answer a selected question",
      "attendance" => "Present or late attendance"
    }.freeze
    ASSIGNMENT_TRIGGERS = %w[assignment_start assignment_submit selected_question].freeze
    TRIGGER_ACTIVITIES = { "first_login" => "login", "timed_login" => "login", "selected_question" => "assignment_submit" }.freeze
    LIMITS = { "day" => "Once per day", "assignment" => "Once per assignment", "campaign" => "Once per campaign" }.freeze
    CONFIG_ATTRIBUTES = %w[name status description rules institute_ids assignment_ids section_ids model_version_id starts_on ends_on reveal_by daily_cap triggers calendar budget_rupees daily_schedule daily_budgets budget_overrides budget_allocations].freeze
    FROZEN_BUDGET_ATTRIBUTES = %w[institute_ids assignment_ids section_ids model_version_id starts_on ends_on budget_rupees daily_schedule daily_budgets budget_overrides calendar budget_allocations].freeze
    MAX_BUDGET_RUPEES = 9_223_372_036_854_775_807

    belongs_to :campaign, class_name: "Rewards::Campaign", inverse_of: :versions
    belongs_to :model_version, class_name: "Rewards::ModelVersion", optional: true

    validates :name, presence: true, length: { maximum: 120 }
    validates :status, inclusion: { in: %w[draft active inactive] }
    validates :description, :rules, length: { maximum: 8_000 }
    validates :daily_cap, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: 10_000 }, allow_nil: true
    before_validation :apply_model_budget
    validate :validate_campaign_scope
    validate :validate_triggers
    validate :validate_model_versions
    validate :validate_budget_configuration

    scope :funded, -> { where(campaign_id: BudgetPlan.select(:campaign_id)) }
    scope :for_institute, ->(id) { where("institute_ids @> ARRAY[?]::bigint[]", id) }

    def self.latest
      latest_ids = select("DISTINCT ON (campaign_id) id").reorder(:campaign_id, created_at: :desc, id: :desc)
      where(id: latest_ids)
    end

    def self.active_using_model?(model_id)
      version_ids = ModelVersion.where(model_id: model_id).pluck(:id)
      latest.where(status: "active").where(
        "model_version_id IN (?) OR EXISTS (SELECT 1 FROM jsonb_each_text(calendar) AS entry WHERE entry.value IN (?))",
        version_ids, version_ids.map(&:to_s)
      ).exists?
    end

    def covers?(date)
      status == "active" && starts_on <= date && ends_on >= date
    end

    def earning_day(date)
      daily_schedule? ? (date - starts_on).to_i + 1 : 0
    end

    def schedule_key(date)
      ((date - starts_on).to_i + 1).to_s
    end

    attr_reader :budget_split

    def apply_model_budget
      # Activated campaigns retain their original reservations, including older multi-model plans.
      if daily_schedule?
        self.model_version_id = nil
        @budget_split = ModelBudgetSplit.new(self, reserved: campaign&.budget_plan&.campaign_version)
        self.daily_budgets = daily_budgets.merge(@budget_split.amounts) if @budget_split.amounts.any?
        self.budget_rupees = @budget_split.total || scheduled_total
        return
      end

      @budget_split = ModelBudgetSplit.new(self, reserved: campaign&.budget_plan&.campaign_version)
      if budget_split.automatic?
        if budget_rupees_before_type_cast.present? && (!valid_budget_rupees? || budget_rupees != model_version.budget_rupees)
          errors.add(:budget_rupees, "must match the selected model budget")
        end
        self.budget_rupees = model_version.budget_rupees
      end
    end

    def scheduled_total
      return unless starts_on && ends_on && ends_on >= starts_on

      duration = (ends_on - starts_on).to_i + 1
      (1..duration).sum do |day|
        amount = daily_budgets[day.to_s]
        return unless amount.is_a?(Integer) && amount.positive?

        amount
      end
    end

    def selected_model_id(date)
      key = daily_schedule? ? schedule_key(date) : ((date - starts_on).to_i + 1).to_s
      calendar.fetch(key, model_version_id)
    end

    def selected_model_version(date)
      selected = selected_model_id(date)
      selected == model_version_id ? model_version : ModelVersion.find(selected)
    end

    def live_assignments
      Assignment.where(id: assignment_ids, institute_id: institute_ids)
    end

    def retired?
      model_version_id.present? && !budgeted?
    end

    def budgeted?
      daily_schedule? || model_version&.model&.distribution == "budgeted"
    end

    def valid_budget_rupees?
      budget_rupees_before_type_cast.to_s.match?(/\A\d{1,19}\z/) && budget_rupees.between?(1, MAX_BUDGET_RUPEES)
    end

    def budget_roster_includes?(participant, date)
      campaign.budget_plan&.entries&.exists?(earning_day: earning_day(date), participant_id: participant.id, institute_id: participant.institute_id)
    end

    def potential_overlaps(today = ZONE.today)
      return [] unless status == "active" && ends_on >= today

      self.class.latest.funded.where(status: "active").where.not(campaign_id: campaign_id)
        .where("starts_on <= ? AND ends_on >= ?", ends_on, [ starts_on, today ].max)
        .where("institute_ids && ARRAY[?]::bigint[]", institute_ids).order(:name, :id).select do |other|
          section_overlap = section_ids.empty? || other.section_ids.empty? || section_ids.intersect?(other.section_ids)
          next false unless section_overlap

          shared_activities = trigger_activities & other.trigger_activities
          shared_activities.intersect?(%w[login attendance]) ||
            (shared_activities.any? && assignment_ids.intersect?(other.assignment_ids))
        end
    end

    def in_assignment_scope?(participant, date:, today:, assignment_id: nil)
      assignments = current_linked_assignments(today)
      return false unless assignments

      if assignment_id
        assignment = assignments.find { |candidate| candidate.id == assignment_id }
        visible_assignment?(assignment, participant, date)
      else
        assignments.empty? || assignments.any? { |assignment| visible_assignment?(assignment, participant, date) }
      end
    end

    def applicable_triggers_for(participant, date:)
      return {} unless budget_roster_includes?(participant, date)

      assignments = current_linked_assignments(date)
      return {} unless assignments

      visible_assignments = assignments.lazy.select { |assignment| visible_assignment?(assignment, participant, date) }
      selected_question = triggers["selected_question"]
      unless selected_question
        return assignments.empty? || visible_assignments.any? ? triggers : {}
      end

      visible_ids = visible_assignments.map(&:id).to_a
      return {} if visible_ids.empty?
      return triggers if AssignmentQuestion.exists?(assignment_id: visible_ids, question_id: selected_question.fetch("question_ids"))

      triggers.except("selected_question")
    end

    def visible_linked_assignments(participant, date:, today:)
      Array(current_linked_assignments(today)).lazy.select { |assignment| visible_assignment?(assignment, participant, date) }
    end

    def available_trigger_keys(cards, rules:, issued_on:, assignment_id:)
      return [] if daily_cap && cards.where(issued_on: issued_on).count >= daily_cap

      rules.filter_map do |kind, options|
        used = cards.where("? = ANY(trigger_keys)", kind)
        case options.fetch("limit")
        when "day" then used = used.where(issued_on: issued_on)
        when "assignment" then used = used.where(assignment_id: assignment_id)
        end
        kind unless used.exists?
      end
    end

    def readonly?
      persisted?
    end

    protected

    def trigger_activities
      triggers.keys.map { |trigger| TRIGGER_ACTIVITIES.fetch(trigger, trigger) }.uniq
    end

    private

    def current_linked_assignments(today)
      assignments = live_assignments.to_a
      return unless assignments.size == assignment_ids.size
      return if assignments.any? { |assignment| assignment.end_date.to_date < today }

      assignments
    end

    def visible_assignment?(assignment, participant, date)
      return false unless assignment&.active? && date.between?(assignment.start_date.to_date, assignment.end_date.to_date)
      return false unless assignment.institute_id == participant.institute_id

      if assignment.assignment_type == "individual"
        assignment.assignment_participants.exists?(participant_id: participant.id)
      else
        section = participant.section
        section&.institute_id == participant.institute_id && assignment.assignment_sections.exists?(section_id: section.id)
      end
    end

    def validate_campaign_scope
      if status == "active"
        errors.add(:institute_ids, "must include at least one institute") if institute_ids.empty?
        errors.add(:starts_on, "is required") if starts_on.nil?
        errors.add(:ends_on, "is required") if ends_on.nil?
      end
      return if status == "inactive"

      if Institute.active.where(id: institute_ids).count != institute_ids.size
        errors.add(:institute_ids, "must refer to active institutes")
      end
      assignments = live_assignments.pluck(:id, :end_date)
      errors.add(:assignment_ids, "must belong to the selected institutes") if assignments.size != assignment_ids.size
      if section_ids.any? && Section.where(id: section_ids, institute_id: institute_ids).count != section_ids.size
        errors.add(:section_ids, "must belong to the selected institutes")
      end
      errors.add(:ends_on, "must be on or after the start date") if starts_on && ends_on && ends_on < starts_on
      errors.add(:reveal_by, "must be on or after the issuance end date") if reveal_by && ends_on && reveal_by < ends_on
      earliest_deadline = assignments.map { |_, deadline| deadline.to_date }.min
      if earliest_deadline && ends_on && ends_on > earliest_deadline
        errors.add(:ends_on, "must be on or before the earliest linked assignment deadline")
      end
    end

    def validate_triggers
      return if status == "inactive"

      errors.add(:triggers, "must include at least one trigger") if status == "active" && triggers.empty?
      triggers.each do |kind, config|
        unless TRIGGERS.key?(kind) && LIMITS.key?(config["limit"])
          errors.add(:triggers, "contains an invalid trigger or limit")
          next
        end
        assignment_trigger = ASSIGNMENT_TRIGGERS.include?(kind)
        if assignment_trigger && assignment_ids.empty?
          errors.add(:triggers, "#{TRIGGERS.fetch(kind)} requires a linked assignment")
        elsif !assignment_trigger && config["limit"] == "assignment"
          errors.add(:triggers, "#{TRIGGERS.fetch(kind)} requires a daily or campaign limit")
        end
        if kind == "timed_login" && !config["time"].to_s.match?(/\A(?:[01]\d|2[0-3]):[0-5]\d\z/)
          errors.add(:triggers, "login requires a valid local time")
        end
        validate_selected_questions(config.fetch("question_ids", [])) if kind == "selected_question"
      end
    end

    def validate_selected_questions(question_ids)
      questions = AssignmentQuestion.where(assignment_id: assignment_ids).where(question_id: question_ids)
      if question_ids.empty? || questions.distinct.count(:question_id) != question_ids.size
        errors.add(:triggers, "selected questions must belong to linked assignments")
      end
    end

    def validate_model_versions
      return if status == "inactive"

      if daily_schedule?
        if status == "active" && starts_on && ends_on && ends_on >= starts_on
          duration = (ends_on - starts_on).to_i + 1
          active_slots = (1..duration).map(&:to_s)
          if active_slots.any? { |slot| calendar[slot].blank? }
            errors.add(:calendar, "must select a reward model for every scheduled day")
          end
        end
      elsif status == "active" && model_version_id.nil?
        errors.add(:model_version, "is required")
      end
      if calendar.keys.any? { |day| !day.match?(/\A[1-9]\d*\z/) }
        errors.add(:calendar, "supports only positive day numbers")
      end
      errors.add(:calendar, "requires a daily schedule") if calendar.any? && !daily_schedule?
      ids = (calendar.values + [ model_version_id ]).compact.uniq
      return if ids.empty?

      published = ModelVersion.where(id: ids, status: "active").joins(:model).merge(Model.active.budgeted)
      if published.count != ids.size
        errors.add(:model_version, "and calendar overrides must refer to published versions of active models")
      elsif !campaign&.budget_plan && published.available_for_allocation.count != ids.size
        errors.add(:model_version, "has an updated budget. Select the latest version for the campaign and scheduled days.")
      end
    end

    def validate_budget_configuration
      budget_split.errors.each { |message| errors.add(:daily_budgets, message) }
      if budget_overrides.present? && !daily_schedule?
        errors.add(:daily_budgets, "require a daily schedule")
      end
      if daily_schedule?
        if daily_budgets.any? { |key, value| !key.match?(/\A[1-9]\d*\z/) || !value.is_a?(Integer) || !value.between?(1, MAX_BUDGET_RUPEES) }
          errors.add(:daily_budgets, "must be positive whole rupees for each scheduled day")
        end
        if status == "active" && budget_rupees.nil?
          errors.add(:daily_budgets, "must cover every earning day")
        end
      elsif daily_budgets.present?
        errors.add(:daily_budgets, "require a daily schedule")
      end
      raw_budget = budget_rupees_before_type_cast
      if raw_budget.present? && !valid_budget_rupees?
        errors.add(:budget_rupees, "must be a positive whole-rupee amount")
      end
      validate_budget_allocations
      return unless status == "active" && budgeted?

      errors.add(:budget_rupees, "is required") if raw_budget.blank? && !daily_schedule?
      errors.add(:assignment_ids, "must include an assignment") if assignment_ids.empty?
      if assignment_ids.any? && ends_on && AssignmentRoster.new(self).assignments.count != assignment_ids.size
        errors.add(:assignment_ids, "must be active and available during the earning window")
      end
      if institute_ids.size > 1 && assignment_ids.any?
        covered_institutes = live_assignments.distinct.pluck(:institute_id)
        if (institute_ids - covered_institutes).any?
          errors.add(:assignment_ids, "must include at least one linked assignment for each selected institute")
        end
      end
    end

    def validate_budget_allocations
      return if budget_allocations.blank?
      unless budget_allocations.is_a?(Hash)
        errors.add(:budget_allocations, "must be a valid mapping")
        return
      end

      { "institutes" => institute_ids, "assignments" => assignment_ids }.each do |group, allowed_ids|
        entries = budget_allocations[group]
        next if entries.blank?

        unless entries.is_a?(Hash)
          errors.add(:budget_allocations, "#{group} allocations must be a valid mapping")
          next
        end
        allowed = allowed_ids.to_set(&:to_s)
        entries.each do |key, value|
          unless allowed.include?(key.to_s)
            errors.add(:budget_allocations, "contains an unselected #{group.singularize}")
            next
          end
          unless value.is_a?(Integer) && value.between?(1, MAX_BUDGET_RUPEES)
            errors.add(:budget_allocations, "#{group.singularize} budgets must be positive whole rupees")
          end
        end
      end

      split_by = budget_allocations["split_by"]
      if split_by.present?
        unless split_by.is_a?(Array) && (split_by.map(&:to_s) - ScopedBudgetDistribution::VALID_MODES).empty?
          errors.add(:budget_allocations, "split modes must be institute, assignment, or section")
        end
      end

      sections = budget_allocations["sections"]
      return if sections.blank?
      unless sections.is_a?(Hash)
        errors.add(:budget_allocations, "sections allocations must be a valid mapping")
        return
      end

      use_composite = Array(split_by).map(&:to_s).include?("assignment")
      allowed_keys = if use_composite
        scope = AssignmentSection.where(assignment_id: assignment_ids)
        scope = scope.where(section_id: section_ids) if section_ids.present?
        scope.pluck(:assignment_id, :section_id)
          .map { |aid, sid| "#{aid}:#{sid}" }.to_set
      else
        scope = Section.where(institute_id: institute_ids)
        scope = scope.where(id: section_ids) if section_ids.present?
        scope.pluck(:id).map(&:to_s).to_set
      end
      sections.each do |key, value|
        unless allowed_keys.include?(key.to_s)
          errors.add(:budget_allocations, "contains an unselected section")
          next
        end
        unless value.is_a?(Integer) && value.between?(1, MAX_BUDGET_RUPEES)
          errors.add(:budget_allocations, "section budgets must be positive whole rupees")
        end
      end
    end
  end
end
