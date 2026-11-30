# Active location share state and latest position fix for a phone device
# (eVwpdj). At most one row per phone; no history trail is stored. Stopping,
# clearing, expiring, pausing, or revoking destroys the row so coordinates are
# wiped immediately.
class CreatePhoneLocationShares < ActiveRecord::Migration[8.1]

  def change
    create_table :phone_location_shares do |t|
      t.references :account, null: false, foreign_key: { on_delete: :cascade }
      t.references :companion_device, null: false, index: { unique: true }, foreign_key: { on_delete: :cascade }
      t.string :mode, limit: 16, null: false
      t.datetime :started_at, null: false
      t.datetime :expires_at
      t.decimal :latitude, precision: 10, scale: 7
      t.decimal :longitude, precision: 10, scale: 7
      t.float :accuracy_meters
      t.datetime :captured_at
      t.timestamps
    end

    reversible do |dir|
      dir.up do
        execute <<~SQL.squish
          UPDATE companion_devices
          SET offered_capabilities = offered_capabilities || '["location"]'::jsonb
          WHERE kind = 'phone'
            AND revoked_at IS NULL
            AND NOT (offered_capabilities ? 'location')
        SQL
      end
    end
  end

end
