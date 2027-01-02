require_relative "../../reward_test_support"

class Rewards::TodaysWinnersTest < ActiveSupport::TestCase
  include RewardTestSupport

  test "returns today's scratched winners for the institute ordered by cash then coins" do
    admin = users(:master_admin)
    institute = institutes(:one)
    other_institute = institutes(:two)
    today = Rewards::ZONE.today
    now = today.in_time_zone(Rewards::ZONE).change(hour: 11)

    model = cash_model(admin, name: "Daily Winner Model", budget_rupees: 1000)

    participant = participants(:one)
    wallet = Rewards::Wallet.open_for!(participant)
    other_wallet = Rewards::Wallet.create!(participant_id: participants(:two).id, institute_id: other_institute.id,
      participant_name: "Other Student", institute_name: other_institute.name)

    campaign_rec = Rewards::Campaign.create!(name: "Today Campaign", status: "active")
    cv = campaign_rec.versions.create!(name: "Today Campaign", status: "active", description: "", rules: "",
      institute_ids: [ institute.id ], assignment_ids: [], model_version_id: model.id,
      starts_on: today, ends_on: today, triggers: {})

    make_card = lambda do |target_wallet, outcome, amount, scratched_at, category = nil|
      event = Rewards::Event.create!(participant_id: target_wallet.participant_id, institute_id: target_wallet.institute_id,
        kind: "login", source_key: SecureRandom.uuid, occurred_at: scratched_at || now, occurred_on: today)
      Rewards::Card.create!(wallet: target_wallet, event: event, campaign: campaign_rec, campaign_version: cv,
        model_version: model, issued_on: today, scratched_at: scratched_at, outcome_type: outcome,
        category: category, amount: amount, trigger_keys: [ "first_login" ])
    end

    cash_win = make_card.call(wallet, "money", 25_000, now, "Jackpot")
    coin_win = make_card.call(wallet, "coins", 50, now + 5.minutes)
    make_card.call(wallet, "better_luck", 0, now + 10.minutes) # excluded
    make_card.call(wallet, "money", 50_000, nil, "Jackpot") # unscratched excluded
    make_card.call(wallet, "money", 50_000, now - 1.day, "Jackpot") # yesterday excluded
    make_card.call(other_wallet, "money", 90_000, now, "Jackpot") # other institute excluded

    query = Rewards::TodaysWinners.new(institute_id: institute.id, date: today)
    assert_equal [ cash_win.id, coin_win.id ], query.entries.map(&:id)
    assert_equal({ winners_count: 1, cash_total: 25_000, coins_total: 50 }, query.summary)
  end
end
