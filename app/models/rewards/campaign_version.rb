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
    LIMITS = { "day" => "Once per day", "assignment" => "Once per assignment", "campaign" => "Once per campaign" }.freeze
    CONFIG_ATTRIBUTES = %w[name status description rules institute_ids assignment_ids model_version_id starts_on ends_on reveal_by daily_cap triggers calendar].freeze

    belongs_to :campaign, class_name: "Rewards::Campaign", inverse_of: :versions
    belongs_to :model_version, class_name: "Rewards::ModelVersion", optional: true

    validates :name, presence: true, length: { maximum: 120 }
    validates :status, inclusion: { in: %w[draft active inactive] }
    validates :description, :rules, length: { maximum: 8_000 }
    validates :daily_cap, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: 10_000 }, allow_nil: true
    validate :validate_campaign_scope
    validate :validate_triggers
    validate :validate_model_versions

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

    def selected_model_version(date)
      override = calendar[(date - starts_on).to_i.succ.to_s]
      override ? ModelVersion.find(override) : model_version
    end

    def live_assignments
      Assignment.where(id: assignment_ids, institute_id: institute_ids)
    end

    def readonly?
      persisted?
    end

    private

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

      if status == "active" && model_version_id.nil?
        errors.add(:model_version, "is required")
      end
      if calendar.keys.any? { |day| !day.match?(/\A(?:[1-9]|1\d|2[0-8])\z/) }
        errors.add(:calendar, "supports only days 1 through 28")
      end
      ids = (calendar.values + [ model_version_id ]).compact.uniq
      return if ids.empty?

      if ModelVersion.where(id: ids, status: "active").joins(:model).merge(Model.active).count != ids.size
        errors.add(:model_version, "and calendar overrides must refer to published versions of active models")
      end
    end
  end
end
