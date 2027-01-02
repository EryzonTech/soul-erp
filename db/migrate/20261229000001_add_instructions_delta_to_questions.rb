class AddInstructionsDeltaToQuestions < ActiveRecord::Migration[8.0]
  def change
    add_column :questions, :instructions_delta, :jsonb
  end
end
