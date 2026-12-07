module Admin
  module Rewards
    class CampaignsController < Admin::BaseController
      class OverlapConfirmationRequired < StandardError; end

      def index
        @campaigns = ::Rewards::Campaign.order(id: :desc).page(params[:page]).per(30)
        @versions = ::Rewards::CampaignVersion.latest.where(campaign_id: @campaigns.select(:id)).index_by(&:campaign_id)
      end

      def new
        @campaign = ::Rewards::Campaign.new
        @version = ::Rewards::CampaignVersion.new(status: "draft", triggers: { "first_login" => { "limit" => "day" } })
        render_form
      end

      def edit
        @campaign = ::Rewards::Campaign.find(params[:id])
        @version = @campaign.current_version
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
        @version.assign_attributes(name: "Copy of #{source.name}".truncate(120), status: "draft")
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
        render json: {
          assignments: request.post? ? assignment_groups(assignments) : assignments.pluck(:id, :title),
          questions: available_questions(assignments.where(id: ids(params[:assignment_ids]))).pluck(:id, :title)
        }
      end

      private

      def save(campaign)
        @campaign = campaign
        campaign_id = campaign.id
        @saved_status = campaign.status || "draft"
        @expected_version_id = params[:expected_version_id]
        @version = ::Rewards::CampaignVersion.new(campaign_attributes)
        @campaign.save_version!(@version.attributes.slice(*::Rewards::CampaignVersion::CONFIG_ATTRIBUTES),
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
        @institutes = Institute.where(active: true).or(Institute.where(id: @version.institute_ids)).order(:name, :id)
        assignments = available_assignments(@version.institute_ids)
        @assignment_groups = assignment_groups(assignments)
        @questions = available_questions(assignments.where(id: @version.assignment_ids))
        selected_models = @version.calendar.values + [ @version.model_version_id ]
        versions = ::Rewards::ModelVersion.where(status: "active").joins(:model).merge(::Rewards::Model.active)
        @model_versions = ::Rewards::ModelVersion.where(id: versions.select(:id))
          .or(::Rewards::ModelVersion.where(id: selected_models.compact)).order(:name, id: :desc)
        render :form, status: status
      end

      def campaign_attributes
        trigger_fields = ::Rewards::CampaignVersion::TRIGGERS.keys.index_with { [ :enabled, :limit, :time, question_ids: [] ] }
        form = params.require(:reward_campaign).permit(:name, :status, :description, :rules, :starts_on, :ends_on, :reveal_by,
          :model_version_id, :daily_cap, institute_ids: [], assignment_ids: [], calendar: {},
          triggers: trigger_fields)
        requested_status = params[:confirm_overlap].present? ? "active" : params[:campaign_status]
        form[:status] = requested_status if %w[draft active inactive].include?(requested_status)
        triggers = (form.delete(:triggers)&.to_h || {}).filter_map do |kind, attributes|
          next unless attributes["enabled"] == "1"

          [ kind, attributes.slice("limit", "time").merge("question_ids" => ids(attributes["question_ids"])) ]
        end.to_h
        calendar = (form.delete(:calendar)&.to_h || {}).reject { |_, value| value.blank? }.transform_values(&:to_i)
        form.merge(name: form[:name].to_s.strip, description: form[:description].to_s, rules: form[:rules].to_s,
          institute_ids: ids(form[:institute_ids]), assignment_ids: ids(form[:assignment_ids]), triggers: triggers, calendar: calendar)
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

      def available_questions(assignments)
        Question.where(id: AssignmentQuestion.where(assignment_id: assignments.reselect(:id).reorder(nil)).select(:question_id)).order(:title, :id)
      end
    end
  end
end
