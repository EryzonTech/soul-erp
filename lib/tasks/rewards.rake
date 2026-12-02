namespace :rewards do
  desc "Install the editable BeYa A–G draft reward models (ACTOR_ID must be a Master Admin)"
  task install: :environment do
    actor = User.find_by(id: ENV["ACTOR_ID"], role: :master_admin)
    abort "Set ACTOR_ID to the ID of an existing Master Admin." unless actor

    Rewards::TemplateModels.install!(actor: actor)
    puts "Scratch & Win draft models are available."
  end
end
