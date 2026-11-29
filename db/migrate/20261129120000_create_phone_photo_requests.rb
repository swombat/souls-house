# Per-conversation foreground photo requests from a resident to a phone
# (eVwpdj, Mira JXkpRr). Expiry and cancellation live on this row so push
# can follow without changing authorization. Foreign keys cascade on
# account/device/agent/chat delete and nullify on message purge so photo
# requests never block deletion.
class CreatePhonePhotoRequests < ActiveRecord::Migration[8.1]

  def change
    create_table :phone_photo_requests do |t|
      t.references :account, null: false, foreign_key: { on_delete: :cascade }
      t.references :companion_device, null: false, foreign_key: { on_delete: :cascade }
      t.references :agent, null: false, foreign_key: { on_delete: :cascade }
      t.references :chat, null: false, foreign_key: { on_delete: :cascade }
      t.references :message, foreign_key: { on_delete: :nullify }
      t.integer :grant_revision, null: false
      t.string :state, limit: 16, null: false, default: "pending"
      t.string :reason, limit: 240
      t.datetime :deadline, null: false
      t.datetime :shown_at
      t.datetime :completed_at
      t.timestamps
    end

    add_index :phone_photo_requests, [ :companion_device_id, :state ],
      name: "index_phone_photo_requests_on_device_and_state"
  end

end
