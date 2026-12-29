module Admin
  module Rewards
    class ModelsController < Admin::BaseController
      def index
        @models = ::Rewards::Model.order(:name, :id).page(params[:page]).per(30)
        template_codes = ::Rewards::TemplateModels::PRESETS.keys
        @templates_missing = ::Rewards::Model.budgeted.where(template_code: template_codes).count < template_codes.size
      end

      def install_templates
        ::Rewards::TemplateModels.install!(actor: current_user)
        redirect_to admin_rewards_models_path, notice: "A–G templates are available in Reward models.", status: :see_other
      end

      def new
        @record = ::Rewards::Model.new(distribution: "budgeted")
        @version = @record.versions.build(status: "draft", coin_share: 0,
          outcomes: [ { "category" => "Jackpot", "budget_share" => 10_000 } ])
        render :form
      end

      def edit
        @record = ::Rewards::Model.find(params[:id])
        @version = @record.current_version
        @expected_version_id = @version.id
        render :form
      end

      def create
        save(::Rewards::Model.new(distribution: "budgeted"))
      end

      def update
        save(::Rewards::Model.find(params[:id]))
      end

      def duplicate
        source = ::Rewards::Model.find(params[:id])
        unless source.budgeted?
          return redirect_to admin_rewards_models_path, alert: "Use New reward model to create a model for future campaigns.", status: :see_other
        end

        version = source.current_version
        record = ::Rewards::Model.new(distribution: "budgeted")
        record.save_version!(name: "Copy of #{version.name}".truncate(120), status: "draft", description: version.description,
          outcomes: version.outcomes, winning_share: version.winning_share, coin_share: version.coin_share,
          budget_rupees: version.budget_rupees, coin_amount: version.coin_amount, actor: current_user)
        redirect_to edit_admin_rewards_model_path(record), notice: "Draft reward model copied.", status: :see_other
      end

      def preview
        @record = params[:editing_id].present? ? ::Rewards::Model.find(params[:editing_id]) : ::Rewards::Model.new(distribution: "budgeted")
        prepare_form
        return budget_preview if @record.budgeted?

        @population = Integer(params[:population].to_s, exception: false)
        @version.valid?
        @version.errors.add(:base, "Enter a sample size from 1 to 1,000,000.") unless @population&.between?(1, 1_000_000)
        @preview = @version.errors.empty?
        render :form, status: @preview ? :ok : :unprocessable_entity
      end

      private

      def budget_preview
        response.headers["Cache-Control"] = "no-store"
        @version.valid?
        messages = @version.errors.where(:outcomes).concat(
          %i[budget_rupees winning_share coin_share coin_amount].flat_map { |attribute| @version.errors.where(attribute) }
        ).map(&:full_message)
        distribution = nil
        if messages.empty? && (@sample_budget.present? || @sample_population.present?)
          population = parse_scaled(@sample_population, 1)
          budget = @version.budget_rupees
          messages << "Enter a sample size from 1 to 1,000,000." unless population&.between?(1, 1_000_000)
          if messages.empty?
            distribution = ::Rewards::BudgetDistribution.new(@version, budget_rupees: budget, population: population)
            messages.concat(distribution.errors.values)
          end
        end
        @budget_preview = { summary: distribution&.summary, messages: messages }
        if params[:live] == "1"
          render partial: "admin/rewards/budget_preview", locals: @budget_preview.merge(model_preview: true)
        else
          render :form, status: messages.empty? ? :ok : :unprocessable_entity
        end
      end

      def prepare_form
        @expected_version_id = params[:expected_version_id]
        attributes = params.require(:reward_model).permit(:name, :description, :status, :budget_rupees, :winning_share, :coin_share, :coin_amount,
          outcomes: [ :kind, :category, :probability, :minimum, :maximum, :winner_share, :budget_share ])
        @raw_rows = (attributes.delete(:outcomes)&.values || []).first(101).map(&:to_h)
        outcomes = @record.budgeted? ? budget_tiers : probability_outcomes
        @version = ::Rewards::ModelVersion.new(name: attributes[:name].to_s.strip, status: attributes[:status],
          description: attributes[:description].to_s, outcomes: outcomes, model: @record)
        if @record.budgeted?
          @sample_budget = attributes[:budget_rupees].to_s
          @version.budget_rupees = @sample_budget.presence
          @sample_population = params[:sample_population].to_s
          @raw_model = attributes
          @version.assign_attributes(winning_share: parse_scaled(attributes[:winning_share], 100),
            coin_share: parse_scaled(attributes[:coin_share], 100), coin_amount: parse_scaled(attributes[:coin_amount], 1))
        end
      end

      def budget_tiers
        @raw_rows.map do |row|
          { "category" => row["category"].to_s.strip, "winner_share" => parse_scaled(row["winner_share"], 100),
            "budget_share" => parse_scaled(row["budget_share"], 100) }
        end
      end

      def probability_outcomes
        @raw_rows.map do |row|
          kind = row["kind"].presence
          minimum = parse_units(row["minimum"], kind)
          maximum = row["maximum"].blank? ? minimum : parse_units(row["maximum"], kind)
          { "kind" => kind, "category" => row["category"].to_s.strip, "weight" => parse_scaled(row["probability"], 100),
            "minimum" => kind == "better_luck" ? 0 : minimum, "maximum" => kind == "better_luck" ? 0 : maximum }
        end
      end

      def save(record)
        @record = record
        prepare_form
        if record.budgeted? && @version.status == "active" && @sample_budget.blank?
          @version.errors.add(:budget_rupees, "is required to publish a model")
          raise ActiveRecord::RecordInvalid, @version
        end
        @record.save_version!(budget_rupees: @version.budget_rupees_before_type_cast, name: @version.name, status: @version.status, description: @version.description,
          outcomes: @version.outcomes, winning_share: @version.winning_share, coin_share: @version.coin_share,
          coin_amount: @version.coin_amount, actor: current_user, expected_version_id: @expected_version_id)
        redirect_to admin_rewards_models_path, notice: "Reward model saved.", status: :see_other
      rescue ::Rewards::StaleRevision => e
        @revision_conflict = true
        @form_errors = [ e.message ]
        render :form, status: :conflict
      rescue ActiveRecord::RecordInvalid => e
        @version = e.record if e.record.is_a?(::Rewards::ModelVersion)
        @form_errors = e.record.errors.full_messages
        @record = ::Rewards::Model.new(distribution: record.distribution) if action_name == "create"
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
