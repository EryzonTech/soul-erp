namespace :rewards do
  desc "Publish the editable BeYa A–G budgeted reward models (ACTOR_ID must be a Master Admin)"
  task install: :environment do
    actor = User.find_by(id: ENV["ACTOR_ID"], role: :master_admin)
    abort "Set ACTOR_ID to the ID of an existing Master Admin." unless actor

    Rewards::TemplateModels.install!(actor: actor)
    puts "Scratch & Win A–G cash models are available."
  end
end
