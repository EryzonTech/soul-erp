class CreateParticipantSupportSessions < ActiveRecord::Migration[8.0]
  def change
    create_table :participant_support_sessions do |t|
      t.references :admin, null: false, foreign_key: { to_table: :users }
      t.references :participant, null: false, foreign_key: true
      t.references :institute, null: false, foreign_key: true
      t.string :origin, null: false
      t.jsonb :filters, null: false, default: {}
      t.datetime :expires_at, null: false
      t.datetime :ended_at
      t.string :end_reason
      t.timestamps
    end
  end
end
