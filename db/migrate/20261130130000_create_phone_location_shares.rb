# Active location share state and latest position fix for a phone device
# (eVwpdj). At most one row per phone; no history trail is stored. Each share
# carries its own share_token (binding background callbacks/stops to that exact
# start) and pinned recipient_ids (intersected with live grants on read).
# Stopping, clearing, expiring (swept every minute), pausing, or revoking
# destroys the row immediately so coordinates never linger.
class CreatePhoneLocationShares < ActiveRecord::Migration[8.1]

  def change
    create_table :phone_location_shares do |t|
      t.references :account, null: false, foreign_key: { on_delete: :cascade }
      t.references :companion_device, null: false, index: { unique: true }, foreign_key: { on_delete: :cascade }
      t.string :share_token, limit: 48, null: false
      t.string :mode, limit: 16, null: false
      t.jsonb :recipient_ids, null: false, default: []
      t.datetime :started_at, null: false
      t.datetime :expires_at
      t.decimal :latitude, precision: 10, scale: 7
      t.decimal :longitude, precision: 10, scale: 7
      t.float :accuracy_meters
      t.datetime :captured_at
      t.timestamps
    end
  end

end
