module RewardsHelper
  def reward_amount(amount, currency)
    if currency == "money"
      number_to_currency(BigDecimal(amount.to_s) / 100, unit: "₹")
    else
      number_with_delimiter(amount)
    end
  end

  def reward_share(basis_points)
    number_with_precision(basis_points.fdiv(100), precision: 2, strip_insignificant_zeros: true) if basis_points
  end

  def reward_rupees(rupees)
    number_to_currency(rupees, unit: "₹", precision: 0)
  end

  def reward_outcome_label(card)
    case card.outcome_type
    when "money" then "#{reward_amount(card.amount, "money")} cash"
    when "coins" then pluralize(card.amount, "coin")
    else "Better Luck Next Time"
    end
  end

  def reward_page_label(time)
    time.in_time_zone(Rewards::ZONE).strftime("%d %b %Y, %l:%M %p")
  end

  def reward_status_badge(status)
    tone = case status
    when "active", "eligible", "paid", "scratched" then "success"
    when "available" then "primary"
    when "pending", "on_hold" then "warning"
    else "secondary"
    end
    tag.span(status.humanize, class: "badge rounded-pill text-#{tone}-emphasis bg-#{tone}-subtle")
  end

  def campaign_issuance_badge(campaign, version)
    return reward_status_badge("retired") if version.retired?
    return reward_status_badge("paused") if campaign.status == "inactive"
    return reward_status_badge(campaign.status) unless campaign.status == "active"

    today = Rewards::ZONE.today
    return reward_status_badge("scheduled") if version.starts_on && today < version.starts_on
    return reward_status_badge("ended") if version.ends_on && today > version.ends_on

    reward_status_badge("active")
  end

  def reward_field_errors(errors, *attributes)
    return unless errors

    messages = attributes.flat_map { |attribute| errors.full_messages_for(attribute) }.uniq
    return if messages.empty?

    tag.ul(class: "reward-field-errors") do
      safe_join(messages.map { |message| tag.li(message) })
    end
  end
end
