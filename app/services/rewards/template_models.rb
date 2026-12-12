module Rewards
  class TemplateModels
    PRESETS = {
      "A" => [ 30, [ 1, 4, 5, 10, 10 ], [ 70, 15, 7, 5, 3 ] ],
      "B" => [ 35, [ 1, 5, 7, 10, 12 ], [ 55, 20, 10, 8, 7 ] ],
      "C" => [ 40, [ 1, 6, 8, 12, 13 ], [ 45, 20, 15, 10, 10 ] ],
      "D" => [ 45, [ 1, 7, 10, 13, 14 ], [ 35, 20, 18, 14, 13 ] ],
      "E" => [ 60, [ 1, 9, 15, 17, 18 ], [ 25, 20, 20, 18, 17 ] ],
      "F" => [ 70, [ 1, 10, 18, 20, 21 ], [ 20, 18, 20, 21, 21 ] ],
      "G" => [ 90, [ 1, 14, 22, 26, 27 ], [ 12, 18, 20, 25, 25 ] ]
    }.freeze
    CATEGORIES = %w[Jackpot Major Standard Entry Small].freeze

    def self.install!(actor:)
      Setting.with_configuration_lock do
        PRESETS.each do |code, (winning_share, winner_shares, budget_shares)|
          next if Model.budgeted.exists?(template_code: code)

          outcomes = CATEGORIES.zip(winner_shares, budget_shares).map do |category, winner_share, budget_share|
            { "category" => category, "winner_share" => winner_share * 100, "budget_share" => budget_share * 100 }
          end
          Model.new(template_code: code, distribution: "budgeted").save_version!(
            name: code, status: "active", description: "BeYa cash distribution preset #{code}.",
            outcomes: outcomes, winning_share: winning_share * 100, coin_share: 0, actor: actor)
        end
      end
    end
  end
end
