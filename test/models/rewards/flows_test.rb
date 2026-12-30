require_relative "../../reward_test_support"
require "test_helper"

module Rewards
  class FlowsTest < ActiveSupport::TestCase
    include RewardTestSupport
    setup do
      @admin = users(:master_admin)
      @student = participants(:two)
      @user = users(:two)
      @institute = institutes(:two)
      @institute.update_columns(active: true)
      @day = ZONE.today
    end

    test "budgeted templates install once and are ready to use without cash amounts" do
      assert_difference -> { Model.where.not(template_code: nil).count }, 7 do
        2.times { TemplateModels.install!(actor: @admin) }
      end
      template = Model.budgeted.find_by!(template_code: "G")
      version = template.current_version
      assert_equal 9000, version.winning_share
      assert_equal({ "category" => "Small", "winner_share" => 2700, "budget_share" => 2500 }, version.outcomes.last)
      assert_nil version.coin_amount
      assert_equal "active", template.reload.status
      assert_equal 1, template.versions.count
    end

    test "a budgeted campaign credits its reserved coin and cash outcomes into separate balances" do
      assignment = linked_assignment
      section = @institute.sections.create!(name: "Budgeted section", code: "CASH", capacity: 20)
      user = @institute.users.create!(first_name: "Cash roster", email: "cash-roster@example.com", password: "test-only-123",
        role: :participant, active: true, section: section)
      participant = Participant.create!(user: user, institute: @institute, section_id: section.id, enrollment_date: @day)
      assignment.assignment_participants.create!(participant: participant)
      model = Model.new(distribution: "budgeted").save_version!(name: "Cash and coins", status: "active", description: "", actor: @admin,
        winning_share: 5_000, coin_share: BASIS_POINTS, coin_amount: 5,
        outcomes: [ { "category" => "Jackpot", "winner_share" => 100, "budget_share" => BASIS_POINTS } ])
      campaign = publish(assignment_ids: [ assignment.id ], model_version_id: model.id, budget_rupees: 200,
        triggers: { "first_login" => { "limit" => "day" } })

      [ @student, participant ].each do |member|
        event = CaptureEvent.login(member.user)
        RewardEventJob.perform_now(member.id)
        card = Card.find_by!(campaign: campaign, event: event)
        assert_empty card.wallet.ledger_entries
        2.times { RevealCard.call(card) }
        assert_equal card.amount, card.wallet.ledger_entries.where(currency: card.outcome_type).sum(:amount)
        assert_equal 1, card.wallet.ledger_entries.count
      end
      assert_equal({ "coins" => 5, "money" => 20_000 }, LedgerEntry.joins(:card).where(reward_cards: { campaign_id: campaign.id })
        .group(:currency).sum(:amount))
    end

    test "daily reservations use the event date, pay once per day and repeat the model after four weeks" do
      assignment = linked_assignment
      assignment.update_columns(end_date: @day + 31)
      base, special = %w[Base Special].map do |name|
        Model.new(distribution: "budgeted").save_version!(name: name, status: "active", description: "", actor: @admin,
          winning_share: BASIS_POINTS, coin_share: 0,
          outcomes: [ { "category" => name, "winner_share" => BASIS_POINTS, "budget_share" => BASIS_POINTS } ])
      end
      budgets = (1..28).to_h { |day| [ day.to_s, day * 10 ] }
      campaign = publish(assignment_ids: [ assignment.id ], ends_on: @day + 28, model_version_id: base.id,
        daily_schedule: true, daily_budgets: budgets, calendar: { "1" => special.id }, budget_rupees: 1,
        triggers: { "first_login" => { "limit" => "day" }, "assignment_start" => { "limit" => "day" } })
      version = campaign.current_version
      assert_equal 4070, version.budget_rupees
      assert_equal 4070, campaign.budget_plan.summary.fetch("allocated_rupees")
      assert_equal 29, campaign.budget_plan.entries.count
      assert_equal base.id, version.selected_model_id(@day + 7)
      assert_equal special.id, version.selected_model_id(@day + 28)

      CaptureEvent.login(@user)
      CaptureEvent.assignment_start(@student, assignment, @day)
      travel_to ZONE.local(@day.year, @day.month, @day.day, 12) + 1.day do
        CaptureEvent.login(@user)
        RewardEventJob.perform_now(@student.id)
      end
      travel_to ZONE.local(@day.year, @day.month, @day.day, 12) + 28.days do
        CaptureEvent.login(@user)
        RewardEventJob.perform_now(@student.id)
      end
      cards = Card.where(campaign: campaign).order(:id)
      assert_equal [ special.id, special.id, base.id, special.id ], cards.pluck(:model_version_id)
      assert_equal [ 1000, 0, 2000, 1000 ], cards.pluck(:amount)
      assert_equal [ 1, 2, 29 ], campaign.budget_plan.entries.where.not(first_card_id: nil).order(:earning_day).pluck(:earning_day)
      cards.each { |card| 2.times { RevealCard.call(card) } }
      assert_equal 4000, cards.first.wallet.available_cash
    end

    test "pending event uses the pinned version effective at capture and pause leaves earned cards revealable" do
      campaign = publish(triggers: { "first_login" => { "limit" => "day" } })
      original = campaign.current_version
      model = original.model_version.model
      event = CaptureEvent.login(@user)
      travel 1.minute do
        next_version = model.save_version!(name: "Edited", status: "active", description: "", actor: @admin,
          winning_share: BASIS_POINTS, coin_share: 0, outcomes: [ cash_tier ], budget_rupees: 200, expected_version_id: original.model_version_id)
        assert_equal original.model_version_id, campaign.current_version.model_version_id
        assert_raises ActiveRecord::RecordInvalid do
          campaign.save_version!(config(original).merge("model_version_id" => next_version.id),
            actor: @admin, expected_version_id: original.id)
        end
        revised = campaign.save_version!(config(original).merge("name" => "Edited"),
          actor: @admin, expected_version_id: original.id)
        RewardEventJob.perform_now(@student.id)

        card = Card.find_by!(event: event)
        assert_equal "money", card.outcome_type
        assert_equal original.id, card.campaign_version_id
        assert_equal original.model_version_id, card.model_version_id

        campaign.save_version!(config(revised).merge("status" => "inactive"), actor: @admin, expected_version_id: revised.id)
        assert_equal "scratched", RevealCard.call(card).status
        assert_equal 15_000, card.wallet.available_cash
      end
    end

    test "India midnight separates login limits and calendar override applies to its own day" do
      travel_to Time.utc(2026, 12, 1, 18, 29, 59) do
        @day = ZONE.today
        special = cash_model(@admin, name: "Special")
        @campaign = publish(triggers: { "first_login" => { "limit" => "day" } }, calendar: { "2" => special.id },
          daily_schedule: true, daily_cap: 1)
        @campaign.budget_plan.entries.where(earning_day: 2).update_all(outcome_type: "coins", amount: 25)
        2.times { CaptureEvent.login(@user) }
        RewardEventJob.perform_now(@student.id)
        assert_equal [ "money" ], Card.where(campaign: @campaign).pluck(:outcome_type)
      end

      travel_to Time.utc(2026, 12, 1, 18, 30, 1) do
        CaptureEvent.login(@user)
        RewardEventJob.perform_now(@student.id)
        cards = Card.where(campaign: @campaign).order(:issued_on)
        assert_equal [ "money", "coins" ], cards.map(&:outcome_type)
        assert_equal [ @day, @day + 1 ], cards.map(&:issued_on)
      end
    end

    test "assignment deadline bounds activation and later changes block issuance" do
      assignment = linked_assignment
      triggers = { "first_login" => { "limit" => "day" } }
      assert_raises ActiveRecord::RecordInvalid do
        publish(triggers: triggers, assignment_ids: [ assignment.id ], ends_on: @day + 8)
      end
      campaign = publish(triggers: triggers, assignment_ids: [ assignment.id ])
      CaptureEvent.login(@user)
      assignment.update_columns(end_date: @day - 1)
      RewardEventJob.perform_now(@student.id)
      assert_not Card.exists?(campaign: campaign)
    end

    test "submission overlap includes selected questions on the same assignment and shared boundary dates" do
      assignment = linked_assignment
      other_assignment = linked_assignment
      question = @institute.questions.create!(title: "Overlap question", question_type: "short_answer", active: true)
      assignment.assignment_questions.create!(question: question)
      candidate = publish(assignment_ids: [ assignment.id ], ends_on: @day + 3,
        triggers: { "assignment_submit" => { "limit" => "day" } }).current_version
      shared = publish(assignment_ids: [ assignment.id ], starts_on: @day + 3,
        triggers: { "selected_question" => { "limit" => "day", "question_ids" => [ question.id ] } }).current_version
      publish(assignment_ids: [ other_assignment.id ], triggers: { "assignment_submit" => { "limit" => "day" } })
      publish(assignment_ids: [ assignment.id ], triggers: { "assignment_start" => { "limit" => "day" } })
      publish(assignment_ids: [ assignment.id ], starts_on: @day + 4, triggers: { "assignment_submit" => { "limit" => "day" } })

      assert_equal [ shared.id ], candidate.potential_overlaps.map(&:id)
    end

    test "cross-institute assignment links cannot be saved or used for rewards" do
      foreign_institute = institutes(:one)
      foreign_institute.update_columns(active: true)
      foreign_assignment = foreign_institute.assignments.create!(title: "Foreign assignment",
        start_date: @day - 1, end_date: @day + 7, assignment_type: "individual", active: true)
      local_section = @institute.sections.create!(name: "Students", code: "REWARDS", capacity: 20)
      assert_not foreign_assignment.assignment_participants.build(participant: @student).valid?
      assert_not foreign_assignment.assignment_sections.build(section: local_section).valid?
      foreign_assignment.section = local_section
      assert_not foreign_assignment.valid?
      assert_includes foreign_assignment.errors[:section], "must belong to the assignment's institute"

      # Simulate legacy data that predates the ownership validation.
      AssignmentParticipant.insert_all!([ { assignment_id: foreign_assignment.id, participant_id: @student.id } ])
      matching = { "first_login" => { "limit" => "day" }, "attendance" => { "limit" => "day" } }
      assert_raises ActiveRecord::RecordInvalid do
        publish(triggers: matching, institute_ids: [ foreign_institute.id, @institute.id ], assignment_ids: [ foreign_assignment.id ])
      end
      local_campaign = publish(triggers: matching, assignment_ids: [ linked_assignment.id ])
      CaptureEvent.login(@user)
      program = training_programs(:two)
      program.update_columns(start_date: @day, end_date: @day, participant_id: @student.id, program_type: "individual")
      program.attendances.create!(participant: @student, date: @day, status: "present", marked_by: @admin)
      RewardEventJob.perform_now(@student.id)
      assert_equal 2, Event.where(participant_id: @student.id).where.not(processed_at: nil).count
      assert_equal [ local_campaign.id ], Card.distinct.pluck(:campaign_id)
      assert_equal 2, Card.where(campaign: local_campaign).count
    end

    test "attendance awards after an absent record changes to late and deduplicates later edits" do
      program = training_programs(:two)
      program.update_columns(start_date: @day - 1, end_date: @day + 1, participant_id: @student.id, program_type: "individual")
      campaign = publish(triggers: { "attendance" => { "limit" => "day" } })
      attendance = program.attendances.create!(participant: @student, date: @day, status: "absent", marked_by: @admin)
      assert_not Event.exists?(participant_id: @student.id, kind: "attendance")
      attendance.update!(status: "late")
      attendance.update!(status: "present")
      attendance.update!(status: "absent")
      attendance.update!(status: "present")
      RewardEventJob.perform_now(@student.id)
      assert_equal 1, Event.where(participant_id: @student.id, kind: "attendance").count
      assert_equal 1, Card.where(campaign: campaign).count
    end

    test "a newly recorded present attendance qualifies on its initial save" do
      program = training_programs(:two)
      program.update_columns(start_date: @day, end_date: @day, participant_id: @student.id, program_type: "individual")
      campaign = publish(triggers: { "attendance" => { "limit" => "campaign" } })
      program.attendances.create!(participant: @student, date: @day, status: "present", marked_by: @admin)
      RewardEventJob.perform_now(@student.id)
      assert_equal 1, Card.where(campaign: campaign).count
    end

    test "better luck and a card past its reveal deadline post no ledger credit" do
      campaign = publish(triggers: { "first_login" => { "limit" => "day" } },
        ends_on: @day, reveal_by: @day)
      set_reserved_prize(campaign, @student, "better_luck", 0)
      CaptureEvent.login(@user)
      RewardEventJob.perform_now(@student.id)
      card = Card.find_by!(campaign: campaign)
      assert_equal "scratched", RevealCard.call(card).status
      assert_empty card.wallet.ledger_entries

      capture_at = (@day + 1).in_time_zone(ZONE) + 1.hour
      travel_to capture_at do
        campaign = publish(triggers: { "first_login" => { "limit" => "day" } },
          starts_on: @day + 1, ends_on: @day + 1, reveal_by: @day + 1)
        event = CaptureEvent.login(@user)
        RewardEventJob.perform_now(@student.id)
        @expiring_card = Card.find_by!(campaign: campaign, event: event)
      end
      travel_to (@day + 2).in_time_zone(ZONE) do
        assert_equal "expired", RevealCard.call(@expiring_card).status
        assert_empty @expiring_card.wallet.ledger_entries
      end
    end

    test "reservation hold and cancellation release cash only after confirmation and paid history preserves credits" do
      campaign = publish(triggers: { "first_login" => { "limit" => "day" } })
      CaptureEvent.login(@user)
      RewardEventJob.perform_now(@student.id)
      card = Card.find_by!(campaign: campaign)
      RevealCard.call(card)
      wallet = card.wallet
      first = ManagePayout.reserve!(wallet, actor: @admin)
      assert_equal first.id, ManagePayout.reserve!(wallet, actor: @admin).id
      assert_equal 0, wallet.available_cash
      ManagePayout.transition!(first, action: "hold", actor: @admin, remarks: "Verify manually")
      assert_equal 0, wallet.available_cash
      assert_raises ManagePayout::InvalidTransition do
        ManagePayout.transition!(first, action: "cancel", actor: @admin)
      end
      ManagePayout.transition!(first, action: "cancel", actor: @admin, confirm_unmade: true)
      assert_equal 15_000, wallet.available_cash
      second = ManagePayout.reserve!(wallet, actor: @admin)
      2.times do
        ManagePayout.transition!(second, action: "pay", actor: @admin, reference: "Unique-123", paid_on: @day)
      end
      assert_equal 0, wallet.available_cash
      assert_equal [ 15_000, -15_000 ], wallet.ledger_entries.order(:id).pluck(:amount)
      assert_equal card.id, second.allocations.first.ledger_entry.card_id
      assert_raises ManagePayout::InvalidTransition do
        ManagePayout.reserve!(wallet, actor: @admin)
      end
    end

    test "new credits stay available during reservation and a paid transfer reference cannot be reused" do
      campaign = publish(triggers: { "first_login" => { "limit" => "day" } })
      CaptureEvent.login(@user)
      RewardEventJob.perform_now(@student.id)
      first_card = Card.find_by!(campaign: campaign)
      RevealCard.call(first_card)
      wallet = first_card.wallet
      reserved = ManagePayout.reserve!(wallet, actor: @admin)
      campaign = publish(triggers: { "first_login" => { "limit" => "day" } })

      travel_to (@day + 1).in_time_zone(ZONE) + 1.hour do
        event = CaptureEvent.login(@user)
        RewardEventJob.perform_now(@student.id)
        RevealCard.call(Card.find_by!(campaign: campaign, event: event))
        assert_equal 15_000, wallet.available_cash
        ManagePayout.transition!(reserved, action: "pay", actor: @admin, reference: "Transfer-123", paid_on: ZONE.today)
        assert_equal 15_000, wallet.available_cash

        next_payout = ManagePayout.reserve!(wallet, actor: @admin)
        assert_raises ManagePayout::InvalidTransition do
          ManagePayout.transition!(next_payout, action: "pay", actor: @admin, reference: "transfer-123", paid_on: ZONE.today)
        end
        assert_equal "pending", next_payout.reload.status
        assert_equal 1, wallet.ledger_entries.where("amount < 0").count
      end
    end

    test "an unavailable operator's open payout can be recovered only by a confirmed handoff" do
      campaign = publish(triggers: { "first_login" => { "limit" => "day" } })
      CaptureEvent.login(@user)
      RewardEventJob.perform_now(@student.id)
      wallet = RevealCard.call(Card.find_by!(campaign: campaign)).wallet
      payout = ManagePayout.reserve!(wallet, actor: @admin)
      @admin.update_columns(active: false)
      replacement = User.create!(role: :master_admin, username: "recovery-test-admin", password: "Test-password-only-123", active: true)

      assert_raises ManagePayout::InvalidTransition do
        ManagePayout.transition!(payout, action: "handoff", actor: @admin, next_operator_id: replacement.id, confirm_handoff: true)
      end
      assert_raises ManagePayout::InvalidTransition do
        ManagePayout.transition!(payout, action: "handoff", actor: replacement, next_operator_id: users(:one).id, confirm_handoff: true)
      end
      assert_raises ManagePayout::InvalidTransition do
        ManagePayout.transition!(payout, action: "handoff", actor: replacement, next_operator_id: replacement.id)
      end
      ManagePayout.transition!(payout, action: "handoff", actor: replacement, next_operator_id: replacement.id, confirm_handoff: true)
      assert_equal "on_hold", payout.reload.status
      assert_equal replacement.id, payout.current_operator_id
      assert_equal 0, wallet.available_cash
      assert_equal 1, wallet.ledger_entries.count
    end

    private

    def linked_assignment
      @institute.assignments.create!(title: "Linked", start_date: @day - 2, end_date: @day + 7,
        assignment_type: "individual", active: true).tap { |assignment| assignment.assignment_participants.create!(participant: @student) }
    end

    def config(version)
      version.attributes.slice(*CampaignVersion::CONFIG_ATTRIBUTES)
    end

    def publish(**attributes)
      defaults = { name: "Flow campaign", status: "active", starts_on: @day, ends_on: @day + 7,
        description: "", rules: "", institute_ids: [ @institute.id ], model_version_id: nil }
      result = defaults.merge(attributes)
      result[:assignment_ids] ||= [ linked_assignment.id ]
      result[:model_version_id] ||= cash_model(@admin).id
      Campaign.new.tap { |campaign| campaign.save_version!(result, actor: @admin) }
    end
  end
end
