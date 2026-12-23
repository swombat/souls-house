# Phone numbers people link to call from (JkREAj). phone_calls is the ledger:
# every call the house asks Twilio for is written there before it is asked
# for, and the limits count its rows.
class CreateLinkedPhoneNumbersAndPhoneCalls < ActiveRecord::Migration[8.1]

  def change
    create_table :linked_phone_numbers do |t|
      t.references :user, null: false, foreign_key: true, index: false
      t.string :number, null: false, limit: 510 # encrypted, deterministic
      t.string :label, limit: 60
      t.string :status, null: false, default: "pending"
      t.string :failure
      t.string :attempt_name # what Twilio's caller ID must be called to be this attempt's
      t.text :validation_code # encrypted; only while pending
      t.string :call_sid
      t.string :caller_id_sid
      t.datetime :requested_at, null: false
      t.datetime :verified_at
      t.timestamps
      t.index [ :user_id, :number ], unique: true
      # Twilio keeps one caller ID per number for the whole house, so one
      # person at a time can hold a number.
      t.index :number, unique: true, where: "status <> 'failed'",
        name: "index_linked_phone_numbers_on_held_number"
    end

    create_table :phone_calls do |t|
      # Null once the person deleted their account: kept for a day so that
      # doesn't hand back the limits.
      t.references :user, foreign_key: true, index: false
      t.references :linked_phone_number, foreign_key: { on_delete: :nullify }
      t.string :kind, null: false
      t.string :to_number, null: false, limit: 510 # encrypted, deterministic
      t.string :from_number, limit: 510 # encrypted
      t.string :callback_token, null: false, index: { unique: true }
      t.string :twilio_sid
      t.string :status, null: false, default: "requested"
      t.integer :duration
      t.string :sip_response_code
      t.string :error_code
      t.string :error_message
      t.string :displayed
      t.datetime :finished_at
      t.timestamps
      t.index [ :user_id, :created_at ]
      t.index [ :to_number, :created_at ]
      t.index :created_at
    end

    # The site's off switch, and which accounts have calling at all.
    add_column :settings, :phone_calls_enabled, :boolean, null: false, default: true
    add_column :accounts, :phone_calls_enabled, :boolean, null: false, default: false
  end

end
