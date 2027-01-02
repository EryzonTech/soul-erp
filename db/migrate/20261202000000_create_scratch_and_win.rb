class CreateScratchAndWin < ActiveRecord::Migration[8.0]
  def change
    create_table :reward_settings do |t|
      t.string :key, null: false
      t.bigint :amount, null: false
      t.index :key, unique: true
      t.check_constraint "amount > 0", name: "reward_settings_positive_amount"
    end

    create_table :reward_models do |t|
      t.string :name, null: false
      t.string :status, null: false
      t.string :template_code
      t.timestamps
      t.index :template_code, unique: true
    end

    create_table :reward_model_versions do |t|
      t.references :model, null: false, foreign_key: { to_table: :reward_models }
      t.string :name, null: false
      t.text :description, null: false
      t.jsonb :outcomes, null: false
      t.string :status, null: false
      t.datetime :created_at, null: false
    end

    create_table :reward_campaigns do |t|
      t.string :name, null: false
      t.string :status, null: false
      t.timestamps
    end

    create_table :reward_campaign_versions do |t|
      t.references :campaign, null: false, foreign_key: { to_table: :reward_campaigns }, index: false
      t.references :model_version, foreign_key: { to_table: :reward_model_versions }
      t.string :name, null: false
      t.string :status, null: false
      t.text :description, null: false
      t.text :rules, null: false
      t.bigint :institute_ids, array: true, default: [], null: false
      t.bigint :assignment_ids, array: true, default: [], null: false
      t.date :starts_on
      t.date :ends_on
      t.date :reveal_by
      t.integer :daily_cap
      t.jsonb :triggers, null: false, default: {}
      t.jsonb :calendar, null: false, default: {}
      t.datetime :created_at, null: false
      t.index [ :campaign_id, :created_at, :id ], name: "reward_campaign_versions_by_time"
      t.index :institute_ids, using: :gin
    end

    create_table :reward_wallets do |t|
      t.bigint :participant_id, null: false
      t.bigint :institute_id, null: false
      t.string :participant_name, null: false
      t.string :institute_name, null: false
      t.timestamps
      t.index [ :institute_id, :participant_id ], unique: true
    end

    create_table :reward_events do |t|
      t.bigint :participant_id, null: false
      t.bigint :institute_id, null: false
      t.string :kind, null: false
      t.string :source_key, null: false
      t.bigint :assignment_id
      t.string :assignment_name
      t.date :source_date
      t.date :occurred_on, null: false
      t.datetime :occurred_at, null: false
      t.datetime :processed_at
      t.boolean :first_login, null: false, default: false
      t.bigint :question_ids, array: true, default: [], null: false
      t.index [ :participant_id, :kind, :source_key ], unique: true, name: "reward_events_unique_source"
      t.index [ :participant_id, :institute_id, :occurred_on, :id ], name: "reward_events_by_participant_day"
      t.index [ :processed_at, :id ], where: "processed_at IS NULL", name: "reward_events_pending"
      t.index [ :participant_id, :id ], where: "processed_at IS NULL", name: "reward_pending_events_by_participant"
      t.index [ :participant_id, :institute_id, :occurred_on ], unique: true,
        where: "first_login", name: "reward_events_one_first_login"
    end

    create_table :reward_matches do |t|
      t.references :event, null: false, foreign_key: { to_table: :reward_events }
      t.references :campaign_version, null: false, foreign_key: { to_table: :reward_campaign_versions }
      t.references :model_version, null: false, foreign_key: { to_table: :reward_model_versions }
      t.bigint :institute_id, null: false
      t.index [ :event_id, :campaign_version_id ], unique: true
      t.index [ :institute_id, :campaign_version_id ]
    end

    create_table :reward_cards do |t|
      t.references :wallet, null: false, foreign_key: { to_table: :reward_wallets }
      t.references :event, null: false, foreign_key: { to_table: :reward_events }
      t.references :campaign, null: false, foreign_key: { to_table: :reward_campaigns }
      t.references :campaign_version, null: false, foreign_key: { to_table: :reward_campaign_versions }
      t.references :model_version, null: false, foreign_key: { to_table: :reward_model_versions }
      t.bigint :assignment_id
      t.string :assignment_name
      t.date :issued_on, null: false
      t.datetime :expires_at
      t.datetime :scratched_at
      t.string :outcome_type, null: false
      t.string :category
      t.bigint :amount, null: false
      t.string :trigger_keys, array: true, null: false
      t.timestamps
      t.index [ :campaign_id, :event_id ], unique: true
      t.index [ :wallet_id, :campaign_id, :issued_on ], name: "reward_cards_for_daily_limit"
      t.index [ :wallet_id, :campaign_id, :assignment_id ], name: "reward_cards_for_assignment_limit"
      t.check_constraint "(outcome_type = 'better_luck' AND amount = 0) OR (outcome_type IN ('money', 'coins') AND amount > 0)",
        name: "reward_cards_valid_outcome"
    end

    create_table :reward_payouts do |t|
      t.references :wallet, null: false, foreign_key: { to_table: :reward_wallets }
      t.bigint :amount, null: false
      t.string :status, null: false
      t.date :paid_on
      t.string :reference
      t.text :remarks
      t.bigint :reserved_by_id, null: false
      t.bigint :paid_by_id
      t.timestamps
      t.index :wallet_id, unique: true, where: "status IN ('pending', 'on_hold')", name: "reward_payouts_one_open_per_wallet"
      t.index "lower(reference)", unique: true, where: "status = 'paid'", name: "reward_payouts_unique_paid_reference"
      t.index [ :status, :created_at ]
      t.check_constraint "amount > 0 AND status IN ('pending', 'on_hold', 'paid', 'cancelled')", name: "reward_payouts_valid_state"
      t.check_constraint "status <> 'paid' OR (paid_on IS NOT NULL AND paid_by_id IS NOT NULL AND reference IS NOT NULL AND btrim(reference) <> '')",
        name: "reward_payouts_paid_details"
    end

    create_table :reward_ledger_entries do |t|
      t.references :wallet, null: false, foreign_key: { to_table: :reward_wallets }
      t.references :card, foreign_key: { to_table: :reward_cards }, index: { unique: true }
      t.references :payout, foreign_key: { to_table: :reward_payouts }, index: { unique: true }
      t.string :currency, null: false
      t.bigint :amount, null: false
      t.datetime :created_at, null: false
      t.index [ :wallet_id, :currency, :created_at ]
      t.index [ :currency, :created_at ]
      t.check_constraint "(card_id IS NOT NULL AND payout_id IS NULL AND amount > 0 AND currency IN ('money', 'coins')) OR (payout_id IS NOT NULL AND card_id IS NULL AND amount < 0 AND currency = 'money')",
        name: "reward_ledger_entries_valid_transaction"
    end

    create_table :reward_payout_allocations do |t|
      t.references :payout, null: false, foreign_key: { to_table: :reward_payouts }
      t.references :ledger_entry, null: false, foreign_key: { to_table: :reward_ledger_entries }
      t.index [ :payout_id, :ledger_entry_id ], unique: true
    end

    create_table :reward_audits do |t|
      t.bigint :actor_id, null: false
      t.string :subject_type, null: false
      t.bigint :subject_id, null: false
      t.string :action, null: false
      t.jsonb :details, null: false, default: {}
      t.datetime :created_at, null: false
      t.index [ :subject_type, :subject_id, :created_at ]
    end
  end
end
