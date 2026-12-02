module Rewards
  class ManagePayout
    class InvalidTransition < StandardError; end

    def self.reserve!(wallet, actor:)
      wallet.with_lock do
        require_active_admin!(actor)
        existing = wallet.payouts.open.first
        if existing
          require_operator!(existing, actor)
          next existing
        end

        amount = wallet.available_cash
        raise InvalidTransition, "This wallet is below the cash payout threshold." if amount < Setting.cash_threshold

        allocated = PayoutAllocation.joins(:payout).where(reward_payouts: { status: "paid", wallet_id: wallet.id })
          .select(:ledger_entry_id)
        entries = wallet.ledger_entries.where(currency: "money").where("amount > 0").where.not(id: allocated)
        raise InvalidTransition, "The available balance could not be reconciled." if entries.sum(:amount) != amount

        payout = wallet.payouts.create!(amount: amount, status: "pending", reserved_by_id: actor.id)
        entries.in_batches(of: 1_000) do |batch|
          payout.allocations.insert_all!(batch.pluck(:id).map { |entry_id| { ledger_entry_id: entry_id } })
        end
        Audit.record!(actor: actor, subject: payout, action: "reserve", details: { amount: amount })
        payout
      end
    end

    def self.transition!(payout, action:, actor:, remarks: nil, reference: nil, paid_on: nil, confirm_unmade: false,
      next_operator_id: nil, confirm_handoff: false)
      payout.wallet.with_lock do
        require_active_admin!(actor)
        payout.reload
        if action == "handoff"
          next handoff!(payout, actor, next_operator_id, confirm_handoff)
        end

        require_operator!(payout, actor)
        next payout if action == "pay" && payout.status == "paid" &&
          payout.reference.casecmp?(reference.to_s.strip) && payout.paid_on == paid_on

        case action
        when "hold"
          require_status!(payout, "pending")
          payout.update!(status: "on_hold", remarks: remarks)
        when "resume"
          require_status!(payout, "on_hold")
          payout.update!(status: "pending", remarks: remarks)
        when "cancel"
          require_status!(payout, "pending", "on_hold")
          raise InvalidTransition, "Confirm that no transfer was made before releasing the reservation." unless confirm_unmade

          payout.update!(status: "cancelled", remarks: remarks)
        when "pay"
          require_status!(payout, "pending")
          reference = reference.to_s.strip
          raise InvalidTransition, "Enter a transfer reference and a valid transfer date." if reference.blank? || !paid_on || paid_on > ZONE.today
          payout.update!(status: "paid", reference: reference, paid_on: paid_on, paid_by_id: actor.id, remarks: remarks)
          payout.wallet.ledger_entries.create!(payout: payout, currency: "money", amount: -payout.amount)
        else
          raise InvalidTransition, "Choose a valid payout action."
        end
        Audit.record!(actor: actor, subject: payout, action: action,
          details: { amount: payout.amount, status: payout.status, paid_on: payout.paid_on })
        payout
      end
    rescue ActiveRecord::RecordNotUnique
      raise InvalidTransition, "This transfer reference is already in use."
    end

    def self.handoff!(payout, actor, next_operator_id, confirmed)
      require_status!(payout, *Payout::OPEN_STATUSES)
      previous_operator_id = payout.current_operator_id
      if Payout.active_operators.exists?(id: previous_operator_id)
        require_operator!(payout, actor)
        require_status!(payout, "on_hold")
      end
      raise InvalidTransition, "Verify the transfer status before handing off the payout." unless confirmed

      next_operator = Payout.active_operators.find_by(id: next_operator_id)
      if !next_operator || next_operator.id == previous_operator_id
        raise InvalidTransition, "Choose a different active Master Admin."
      end

      payout.update!(operator_id: next_operator.id, status: "on_hold")
      Audit.record!(actor: actor, subject: payout, action: "handoff",
        details: { previous_operator_id: previous_operator_id, operator_id: next_operator.id, status: payout.status })
      payout
    end

    def self.require_active_admin!(actor)
      return if Payout.active_operators.exists?(id: actor.id)

      raise InvalidTransition, "Only an active Master Admin can manage payouts."
    end

    def self.require_operator!(payout, actor)
      return if payout.current_operator_id == actor.id

      raise InvalidTransition, "This payout is assigned to another operator."
    end

    def self.require_status!(payout, *statuses)
      return if statuses.include?(payout.status)

      raise InvalidTransition, "This payout is #{payout.status.humanize.downcase}. Refresh the report before trying again."
    end
    private_class_method :handoff!, :require_active_admin!, :require_operator!, :require_status!
  end
end
