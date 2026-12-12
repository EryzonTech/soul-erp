require "test_helper"

module Rewards
  class ConcurrencyTest < ActiveSupport::TestCase
    self.use_transactional_tests = false

    test "independent connections issue, reveal, reserve and record payment once" do
      @actor = users(:master_admin)
      @student = participants(:two)
      @institute = @student.institute
      @institute.update_columns(active: true)
      day = ZONE.today
      @model = Model.new
      @model_version = @model.save_version!(name: "Concurrency model", status: "active", description: "", actor: @actor,
        outcomes: [ { "kind" => "money", "weight" => BASIS_POINTS, "minimum" => 20_000, "maximum" => 20_000 } ])
      @campaign = Campaign.new
      @campaign_version = @campaign.save_version!({ name: "Concurrency campaign", status: "active", description: "", rules: "",
        institute_ids: [ @institute.id ], model_version_id: @model_version.id, starts_on: day, ends_on: day + 1,
        triggers: { "first_login" => { "limit" => "day" } } }, actor: @actor)
      @event = CaptureEvent.login(@student.user)

      simultaneously { IssueCards.new(@student.id).call }
      cards = Card.where(event: @event, campaign: @campaign)
      assert_equal 1, cards.count
      card = cards.first
      @wallet = card.wallet

      simultaneously { RevealCard.call(Card.find(card.id)) }
      assert_equal 1, @wallet.ledger_entries.count
      assert_equal 20_000, @wallet.available_cash

      @other_actor = User.create!(role: :master_admin, username: "concurrent-test-admin", password: "Test-password-only-123", active: true)
      operators = Queue.new
      operators << @actor << @other_actor
      attempts = simultaneously do
        ManagePayout.reserve!(Wallet.find(@wallet.id), actor: operators.pop)
      rescue ManagePayout::InvalidTransition => e
        e
      end
      @payout = attempts.grep(Payout).sole
      assert_equal "This payout is assigned to another operator.", attempts.grep(ManagePayout::InvalidTransition).sole.message
      assert_equal 1, @wallet.payouts.open.count
      operator = [ @actor, @other_actor ].find { |actor| actor.id == @payout.current_operator_id }
      assert_equal @payout.id, ManagePayout.reserve!(Wallet.find(@wallet.id), actor: operator).id

      simultaneously { ManagePayout.transition!(Payout.find(@payout.id), action: "pay", actor: operator, reference: "Concurrent-#{@payout.id}", paid_on: day) }
      assert_equal [ 20_000, -20_000 ], @wallet.ledger_entries.order(:id).pluck(:amount)
      assert_equal 0, @wallet.available_cash
    end

    test "budgeted campaigns use the reservation once under concurrent event processing" do
      @actor = users(:master_admin)
      @student = participants(:two)
      @institute = @student.institute
      @institute.update_columns(active: true)
      day = ZONE.today
      @assignment = @institute.assignments.create!(title: "Cash concurrency assignment", assignment_type: "individual",
        start_date: day, end_date: day + 2, active: true)
      @assignment.assignment_participants.create!(participant: @student)
      @model = Model.new(distribution: "budgeted")
      @model_version = @model.save_version!(name: "Budgeted concurrency model", status: "active", description: "", actor: @actor,
        winning_share: BASIS_POINTS, coin_share: 0, outcomes: [ { "category" => "Jackpot", "winner_share" => BASIS_POINTS,
          "budget_share" => BASIS_POINTS } ])
      @campaign = Campaign.new
      @campaign_version = @campaign.save_version!({ name: "Budgeted concurrency campaign", status: "active", description: "", rules: "",
        institute_ids: [ @institute.id ], assignment_ids: [ @assignment.id ], budget_rupees: 224, model_version_id: @model_version.id,
        starts_on: day, ends_on: day + 1, triggers: { "first_login" => { "limit" => "day" }, "assignment_start" => { "limit" => "day" } } }, actor: @actor)
      @event = CaptureEvent.login(@student.user)
      @extra_event = CaptureEvent.assignment_start(@student, @assignment, day)

      simultaneously { IssueCards.new(@student.id).call }
      cards = Card.where(campaign: @campaign).order(:event_id).to_a
      assert_equal [ "money", "better_luck" ], cards.map(&:outcome_type)
      assert_equal [ 22_400, 0 ], cards.map(&:amount)
      prize_card = cards.first
      @wallet = prize_card.wallet
      assert_equal prize_card.id, @campaign.budget_plan.entries.sole.first_card_id
      simultaneously { RevealCard.call(Card.find(prize_card.id)) }
      assert_equal 1, @wallet.ledger_entries.count
      assert_equal 22_400, @wallet.available_cash
    end

    teardown do
      # Threaded operations commit on separate connections. Clean up only the records this test owns.
      if @payout
        PayoutAllocation.where(payout_id: @payout.id).delete_all
        LedgerEntry.where(payout_id: @payout.id).delete_all
        Audit.where(subject_type: Payout.name, subject_id: @payout.id).delete_all
        Payout.where(id: @payout.id).delete_all
      end
      if @campaign_version
        if (plan = @campaign.budget_plan)
          BudgetEntry.where(budget_plan_id: plan.id).delete_all
          plan.destroy!
        end
        LedgerEntry.where(card_id: Card.where(campaign_version_id: @campaign_version.id).select(:id)).delete_all
        Card.where(campaign_version_id: @campaign_version.id).delete_all
        Match.where(campaign_version_id: @campaign_version.id).delete_all
        CampaignVersion.where(id: @campaign_version.id).delete_all
        Audit.where(subject_type: Campaign.name, subject_id: @campaign.id).delete_all
        Campaign.where(id: @campaign.id).delete_all
      end
      if @model_version
        ModelVersion.where(id: @model_version.id).delete_all
        Audit.where(subject_type: Model.name, subject_id: @model.id).delete_all
        Model.where(id: @model.id).delete_all
      end
      Event.where(id: @event.id).delete_all if @event
      Event.where(id: @extra_event.id).delete_all if @extra_event
      @assignment&.destroy!
      Wallet.where(id: @wallet.id).delete_all if @wallet && @wallet.ledger_entries.empty? && @wallet.cards.empty?
      @institute&.update_columns(active: false)
      @other_actor&.destroy!
    end

    private

    def simultaneously
      ready = Queue.new
      gate = Queue.new
      threads = Array.new(2) do
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            ready << true
            gate.pop
            yield
          end
        end
      end
      threads.size.times { ready.pop }
      threads.size.times { gate << true }
      threads.map(&:value)
    ensure
      threads&.each(&:join)
    end
  end
end
