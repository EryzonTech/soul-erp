module Rewards
  class TemplateModels
    WINNER_PERCENTAGES = {
      "A" => [ 1, 4, 5, 10, 10 ],
      "B" => [ 1, 5, 7, 10, 12 ],
      "C" => [ 1, 6, 8, 12, 13 ],
      "D" => [ 1, 7, 10, 13, 14 ],
      "E" => [ 1, 9, 15, 17, 18 ],
      "F" => [ 1, 10, 18, 20, 21 ],
      "G" => [ 1, 14, 22, 26, 27 ]
    }.freeze
    CATEGORIES = %w[Jackpot Major Standard Entry Small].freeze

    def self.install!(actor:)
      Setting.with_configuration_lock do
        WINNER_PERCENTAGES.each do |code, percentages|
          next if Model.exists?(template_code: code)

          outcomes = CATEGORIES.zip(percentages).map { |category, weight| { "category" => category, "weight" => weight * 100 } }
          outcomes << { "kind" => "better_luck", "weight" => (100 - percentages.sum) * 100, "minimum" => 0, "maximum" => 0 }
          # The configuration lock is already held through this transaction.
          Model.new(template_code: code).save_version!(name: code, status: "draft",
            description: "BeYa starting probabilities. Set winning outcome types and amounts before activation.",
            outcomes: outcomes, actor: actor)
        end
      end
    end
  end
end
