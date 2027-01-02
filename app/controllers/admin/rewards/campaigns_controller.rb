module Admin
  module Rewards
    class CampaignsController < Admin::BaseController
      class OverlapConfirmationRequired < StandardError; end

      def index
        @campaigns = ::Rewards::Campaign.order(id: :desc).page(params[:page]).per(30)
        campaign_ids = @campaigns.map(&:id)
        @versions = ::Rewards::CampaignVersion.latest.where(campaign_id: campaign_ids)
          .includes(model_version: :model).index_by(&:campaign_id)
        @deletable_campaign_ids = ::Rewards::Campaign.where(id: campaign_ids).reject(&:in_use?).map(&:id).to_set
      end

      def destroy
        campaign = ::Rewards::Campaign.find(params[:id])
        if campaign.delete_if_unused!(actor: current_user)
          redirect_to admin_rewards_root_path, notice: "Campaign deleted.", status: :see_other
        else
          redirect_to admin_rewards_root_path, alert: campaign.errors.full_messages.to_sentence, status: :see_other
        end
      end

      def show
        @campaign = ::Rewards::Campaign.find(params[:id])
        @version = @campaign.current_version
        @institutes = Institute.where(id: @version.institute_ids).order(:name, :id)
        @assignments = Assignment.where(id: @version.assignment_ids).includes(:institute).order(:title, :id)
        @sections = @version.section_ids.any? ? Section.where(id: @version.section_ids).includes(:institute).order(:name, :id) : []
        question_ids = Array(@version.triggers.dig("selected_question", "question_ids"))
        @selected_questions = question_ids.any? ? Question.where(id: question_ids).order(:title, :id) : []
        @model_version = @version.model_version
      end

      def new
        @campaign = ::Rewards::Campaign.new
        @version = ::Rewards::CampaignVersion.new(status: "draft", triggers: { "first_login" => { "limit" => "day" } })
        render_form
      end

      def edit
        @campaign = ::Rewards::Campaign.find(params[:id])
        @version = @campaign.current_version
        if @version.retired?
          return redirect_to admin_rewards_root_path, alert: "This campaign has retired. Duplicate it to choose a new model and budget."
        end
        @expected_version_id = @version.id
        render_form
      end

      def create
        save(::Rewards::Campaign.new)
      end

      def update
        save(::Rewards::Campaign.find(params[:id]))
      end

      def duplicate
        source = ::Rewards::Campaign.find(params[:id]).current_version
        @campaign = ::Rewards::Campaign.new
        @version = ::Rewards::CampaignVersion.new(source.attributes.slice(*::Rewards::CampaignVersion::CONFIG_ATTRIBUTES))
        @version.assign_attributes(name: "Copy of #{source.name}".truncate(120), status: "draft", budget_rupees: nil, daily_budgets: {})
        split_by = Array(source.budget_allocations&.dig("split_by")).map(&:to_s) & ::Rewards::ScopedBudgetDistribution::VALID_MODES
        @version.budget_allocations = split_by.any? ? { "split_by" => ::Rewards::ScopedBudgetDistribution::VALID_MODES & split_by } : {}
        @version.assign_attributes(model_version_id: nil, calendar: {}) if source.retired?
        # A copied schedule may need adjustment if its linked records have changed.
        @campaign.save_version!(@version.attributes.slice(*::Rewards::CampaignVersion::CONFIG_ATTRIBUTES), actor: current_user)
        redirect_to edit_admin_rewards_campaign_path(@campaign), notice: "Draft campaign copied.", status: :see_other
      rescue ActiveRecord::RecordInvalid => e
        @campaign = ::Rewards::Campaign.new
        @form_errors = e.record.errors.full_messages
        render_form(status: :unprocessable_entity)
      end

      def options
        response.headers["Cache-Control"] = "no-store"
        assignments = available_assignments(ids(params[:institute_ids]))
        options = { questions: available_questions(assignments.where(id: ids(params[:assignment_ids]))) }
        unless params[:questions_only] == true
          options[:assignments] = request.post? ? assignment_groups(assignments) : assignments.pluck(:id, :title)
        end
        render json: options
      end

      def preview
        response.headers["Cache-Control"] = "no-store"
        @version = ::Rewards::CampaignVersion.new(campaign_attributes)
        prepare_budget_preview
        split_editor_html = if @version.daily_schedule? && !@budget_locked
          render_to_string(partial: "admin/rewards/campaigns/daily_split_editor", formats: [ :html ],
            locals: { summary: @budget_preview[:summary] })
        else
          ""
        end
        render json: { population: @participant_count, amounts: @version.daily_budgets.transform_values(&:to_s),
          total: @version.budget_rupees&.to_s, split: render_to_string(partial: "admin/rewards/campaigns/model_split", formats: [ :html ]),
          split_editor: split_editor_html,
          html: render_to_string(partial: "admin/rewards/budget_preview", formats: [ :html ], locals: @budget_preview) }
      end

      private

      def save(campaign)
        @campaign = campaign
        campaign_id = campaign.id
        @saved_status = campaign.status || "draft"
        @expected_version_id = params[:expected_version_id]
        attributes = campaign_attributes
        @version = ::Rewards::CampaignVersion.new(attributes)
        @campaign.save_version!(attributes,
          actor: current_user, expected_version_id: @expected_version_id) do |version|
          confirm_overlaps!(version, campaign_id)
        end
        redirect_to admin_rewards_root_path, notice: "Campaign saved.", status: :see_other
      rescue OverlapConfirmationRequired
        @campaign = ::Rewards::Campaign.new if campaign_id.nil?
        render_form(status: :unprocessable_entity)
      rescue ::Rewards::StaleRevision => e
        @revision_conflict = true
        @form_errors = [ e.message ]
        render_form(status: :conflict)
      rescue ActiveRecord::RecordInvalid => e
        @field_errors = e.record.errors
        @form_errors = e.record.errors.full_messages
        @campaign = ::Rewards::Campaign.new if action_name == "create"
        render_form(status: :unprocessable_entity)
      end

      def confirm_overlaps!(version, campaign_id)
        overlaps = version.potential_overlaps
        return if overlaps.empty?

        config = version.attributes.slice(*::Rewards::CampaignVersion::CONFIG_ATTRIBUTES)
        confirmation = [ current_user.id, campaign_id, @expected_version_id, Digest::SHA256.hexdigest(config.to_json), overlaps.map(&:id) ]
        verifier = Rails.application.message_verifier("reward-campaign-overlap")
        return if verifier.verified(params[:confirm_overlap].to_s) == confirmation

        @overlapping_campaigns = overlaps
        @overlap_confirmation = verifier.generate(confirmation)
        raise OverlapConfirmationRequired
      end

      def render_form(status: :ok)
        @saved_status ||= @campaign.status || "draft"
        @budget_plan = @campaign.budget_plan if @campaign.persisted?
        @budget_locked = @campaign.persisted? && @campaign.budget_locked?
        @has_unissued_plan = @budget_plan.present? && !@budget_locked
        @issued_cards_count = @budget_locked ? ::Rewards::Card.where(campaign_id: @campaign.id).count : 0
        if @budget_locked
          @version.assign_attributes(@budget_plan.campaign_version.attributes.slice(*::Rewards::CampaignVersion::FROZEN_BUDGET_ATTRIBUTES))
        end
        @institutes = Institute.where(active: true).or(Institute.where(id: @version.institute_ids)).order(:name, :id)
        assignments = available_assignments(@version.institute_ids)
        selectable_institute_ids = @budget_locked ? @version.institute_ids : @institutes.reselect(:id).reorder(nil)
        @available_assignment_groups = assignment_groups(available_assignments(selectable_institute_ids))
        @assignment_groups = @available_assignment_groups.select { |group| @version.institute_ids.include?(group.fetch(:id)) }
        @available_section_groups = section_groups(selectable_institute_ids)
        @section_groups = @available_section_groups.select { |group| @version.institute_ids.include?(group.fetch(:id)) }
        @questions = available_questions(assignments.where(id: @version.assignment_ids))
        selected_models = (@version.calendar.values + [ @version.model_version_id ]).compact
        versions = ::Rewards::ModelVersion.available_for_allocation.where(status: "active").joins(:model).merge(::Rewards::Model.active.budgeted)
        @model_versions = ::Rewards::ModelVersion.where(id: versions.select(:id))
          .or(::Rewards::ModelVersion.where(id: selected_models, model_id: ::Rewards::Model.budgeted.select(:id))).includes(:model).order(:name, id: :desc)
        prepare_budget_preview
        render :form, status: status
      end

      def prepare_budget_preview
        @version.apply_model_budget
        if @budget_locked
          summary = @budget_plan.summary
          @participant_count = summary.fetch("population")
          @budget_preview = { summary: summary, messages: [], locked: true }
          return
        end

        @participant_count = @version.assignment_ids.empty? ? 0 : ::Rewards::AssignmentRoster.new(@version).count
        @budget_preview = { summary: nil, messages: [], empty_message: "Choose assignments and enter a total cash budget to see the distribution." }
        return unless @version.budgeted? && (@version.daily_schedule? || @version.budget_rupees_before_type_cast.present?)

        distribution = if @version.daily_schedule?
          ::Rewards::DailyBudgetDistribution.new(@version, roster: ::Rewards::AssignmentRoster.new(@version))
        elsif @version.valid_budget_rupees? && @version.institute_ids.any?
          ::Rewards::ScopedBudgetDistribution.new(@version, roster: ::Rewards::AssignmentRoster.new(@version))
        else
          budget = @version.budget_rupees if @version.valid_budget_rupees?
          ::Rewards::BudgetDistribution.new(@version.model_version, budget_rupees: budget, population: @participant_count)
        end
        @budget_preview = { summary: distribution.summary, messages: distribution.errors.values, locked: false }
      end

      def campaign_attributes
        trigger_fields = ::Rewards::CampaignVersion::TRIGGERS.keys.index_with { [ :enabled, :limit, :time, question_ids: [] ] }
        form = params.require(:reward_campaign).permit(:name, :status, :description, :rules, :starts_on, :ends_on, :reveal_by,
          :model_version_id, :daily_cap, :budget_rupees, :daily_schedule,
          institute_ids: [], assignment_ids: [], section_ids: [], calendar: {}, daily_budgets: {}, budget_overrides: {},
          budget_allocations: { split_by: [], institutes: {}, assignments: {}, sections: {} },
          triggers: trigger_fields)
        requested_status = params[:confirm_overlap].present? ? "active" : params[:campaign_status]
        form[:status] = requested_status if %w[draft active inactive].include?(requested_status)
        triggers = (form.delete(:triggers)&.to_h || {}).filter_map do |kind, attributes|
          next unless attributes["enabled"] == "1"

          [ kind, attributes.slice("limit", "time").merge("question_ids" => ids(attributes["question_ids"])) ]
        end.to_h
        calendar = (form.delete(:calendar)&.to_h || {}).reject { |_, value| value.blank? }.transform_values(&:to_i)
        overrides = amounts(form.delete(:budget_overrides))
        budgets = amounts(form.delete(:daily_budgets))
        raw_allocations = form.delete(:budget_allocations)&.to_h || {}
        split_by = ::Rewards::ScopedBudgetDistribution::VALID_MODES & Array(raw_allocations["split_by"]).map(&:to_s)
        is_daily = ActiveModel::Type::Boolean.new.cast(form[:daily_schedule])
        raw_daily = is_daily ? params.dig(:reward_campaign, :budget_allocations, :daily) : nil
        allocations = {
          "split_by" => split_by,
          "institutes" => is_daily ? {} : amounts(raw_allocations["institutes"]),
          "assignments" => is_daily ? {} : amounts(raw_allocations["assignments"]),
          "sections" => is_daily ? {} : amounts(raw_allocations["sections"]),
          "daily" => is_daily ? normalize_daily_allocations(raw_daily) : {}
        }.reject { |_, value| value.empty? }
        form.merge(budget_overrides: overrides, daily_budgets: budgets, budget_allocations: allocations,
          name: form[:name].to_s.strip, description: form[:description].to_s, rules: form[:rules].to_s,
          institute_ids: ids(form[:institute_ids]), assignment_ids: ids(form[:assignment_ids]), section_ids: ids(form[:section_ids]), triggers: triggers, calendar: calendar)
      end

      def normalize_daily_allocations(raw_daily)
        source = raw_daily.respond_to?(:to_unsafe_h) ? raw_daily.to_unsafe_h : raw_daily
        return {} unless source.is_a?(Hash)

        source.each_with_object({}) do |(day_key, day_hash), out|
          next unless day_key.to_s.match?(/\A[1-9]\d*\z/) && day_hash.is_a?(Hash)

          cleaned = %w[institutes assignments sections].each_with_object({}) do |group, grp_out|
            vals = amounts(day_hash[group])
            grp_out[group] = vals if vals.any?
          end
          out[day_key.to_s] = cleaned if cleaned.any?
        end
      end

      def amounts(fields)
        (fields&.to_h || {}).reject { |_, value| value.blank? }.transform_values do |value|
          value.to_s.match?(/\A\d{1,19}\z/) ? value.to_i : value.to_s
        end
      end

      def ids(values)
        Array(values).filter_map { |value| Integer(value.to_s, exception: false) }.select(&:positive?).uniq
      end

      def available_assignments(institutes)
        Assignment.where(institute_id: institutes).order(:title, :id)
      end

      def assignment_groups(assignments)
        by_institute = assignments.pluck(:institute_id, :id, :title, :start_date, :end_date, :active).group_by(&:first)
        Institute.where(id: by_institute.keys).order(:name, :code, :id).pluck(:id, :name, :code).map do |id, name, code|
          label = code.present? ? "#{name} (#{code})" : name
          options = by_institute.fetch(id).map do |_, assignment_id, title, start_date, end_date, active|
            [ assignment_id, title, start_date.to_date.iso8601, end_date.to_date.iso8601, active ]
          end
          { id: id, label: label, options: options }
        end
      end

      def section_groups(institutes)
        by_institute = Section.active.where(institute_id: institutes).order(:name, :id)
          .pluck(:institute_id, :id, :name, :code).group_by(&:first)
        Institute.where(id: by_institute.keys).order(:name, :code, :id).pluck(:id, :name, :code).map do |id, name, code|
          label = code.present? ? "#{name} (#{code})" : name
          options = by_institute.fetch(id).map do |_, section_id, section_name, section_code|
            title = section_code.present? ? "#{section_name} (#{section_code})" : section_name
            [ section_id, title ]
          end
          { id: id, label: label, options: options }
        end
      end

      def available_questions(assignments)
        assignment_scope = assignments.reselect(:id).reorder(nil)
        links = AssignmentQuestion.where(assignment_id: assignment_scope).pluck(:question_id, :assignment_id)
          .group_by(&:first).transform_values { |rows| rows.map(&:last).uniq }
        return [] if links.empty?

        Question.left_joins(:question_category).where(id: links.keys).order(:title, :id)
          .pluck(:id, :title, :question_type, :institute_id, :question_category_id, "question_categories.name", :required)
          .map do |id, title, qtype, inst_id, cat_id, cat_name, req|
            [ id, title, qtype, links[id].join(","), inst_id.to_s, cat_id.to_s, cat_name.to_s, req ? "1" : "0" ]
          end
      end
    end
  end
end
