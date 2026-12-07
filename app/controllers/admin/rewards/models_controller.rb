module Admin
  module Rewards
    class ModelsController < Admin::BaseController
      def index
        @models = ::Rewards::Model.order(:name, :id).page(params[:page]).per(30)
        template_codes = ::Rewards::TemplateModels::WINNER_PERCENTAGES.keys
        @templates_missing = ::Rewards::Model.where(template_code: template_codes).count < template_codes.size
      end

      def install_templates
        ::Rewards::TemplateModels.install!(actor: current_user)
        redirect_to admin_rewards_models_path, notice: "A–G templates are available in Reward models.", status: :see_other
      end

      def new
        @record = ::Rewards::Model.new
        @version = ::Rewards::ModelVersion.new(status: "draft", outcomes: [
          { "kind" => "better_luck", "weight" => 10_000, "minimum" => 0, "maximum" => 0 }
        ])
        render :form
      end

      def edit
        @record = ::Rewards::Model.find(params[:id])
        @version = @record.current_version
        @expected_version_id = @version.id
        render :form
      end

      def create
        save(::Rewards::Model.new)
      end

      def update
        save(::Rewards::Model.find(params[:id]))
      end

      def duplicate
        version = ::Rewards::Model.find(params[:id]).current_version
        record = ::Rewards::Model.new
        record.save_version!(name: "Copy of #{version.name}".truncate(120), status: "draft", description: version.description,
          outcomes: version.outcomes, actor: current_user)
        redirect_to edit_admin_rewards_model_path(record), notice: "Draft reward model copied.", status: :see_other
      end

      def preview
        @record = params[:editing_id].present? ? ::Rewards::Model.find(params[:editing_id]) : ::Rewards::Model.new
        prepare_form
        @population = Integer(params[:population].to_s, exception: false)
        @version.valid?
        @version.errors.add(:base, "Enter a sample size from 1 to 1,000,000.") unless @population&.between?(1, 1_000_000)
        @preview = @version.errors.empty?
        render :form, status: @preview ? :ok : :unprocessable_entity
      end

      private

      def prepare_form
        @expected_version_id = params[:expected_version_id]
        attributes = params.require(:reward_model).permit(:name, :description, :status,
          outcomes: [ :kind, :category, :probability, :minimum, :maximum ])
        @raw_rows = (attributes.delete(:outcomes)&.values || []).first(101).map(&:to_h)
        outcomes = @raw_rows.map do |row|
          kind = row["kind"].presence
          minimum = parse_units(row["minimum"], kind)
          maximum = row["maximum"].blank? ? minimum : parse_units(row["maximum"], kind)
          { "kind" => kind, "category" => row["category"].to_s.strip, "weight" => parse_scaled(row["probability"], 100),
            "minimum" => kind == "better_luck" ? 0 : minimum, "maximum" => kind == "better_luck" ? 0 : maximum }
        end
        @version = ::Rewards::ModelVersion.new(name: attributes[:name].to_s.strip, status: attributes[:status],
          description: attributes[:description].to_s, outcomes: outcomes, model: @record)
      end

      def save(record)
        @record = record
        prepare_form
        @record.save_version!(name: @version.name, status: @version.status, description: @version.description,
          outcomes: @version.outcomes, actor: current_user, expected_version_id: @expected_version_id)
        redirect_to admin_rewards_models_path, notice: "Reward model saved.", status: :see_other
      rescue ::Rewards::StaleRevision => e
        @revision_conflict = true
        @form_errors = [ e.message ]
        render :form, status: :conflict
      rescue ActiveRecord::RecordInvalid => e
        @version = e.record if e.record.is_a?(::Rewards::ModelVersion)
        @form_errors = e.record.errors.full_messages
        @record = ::Rewards::Model.new if action_name == "create"
        render :form, status: :unprocessable_entity
      end

      def parse_units(value, kind)
        return nil if value.blank?

        parse_scaled(value, kind == "money" ? 100 : 1)
      end

      def parse_scaled(value, scale)
        pattern = scale == 100 ? /\A\d{1,10}(?:\.\d{1,2})?\z/ : /\A\d{1,10}\z/
        (BigDecimal(value) * scale).to_i if value.to_s.match?(pattern)
      end
    end
  end
end
