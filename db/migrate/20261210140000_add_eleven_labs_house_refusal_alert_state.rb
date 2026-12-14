# ElevenLabs refusing the house key for billing or quota (jNyvde): when the
# episode opened, which status opened it, and which site admins have been told.
class AddElevenLabsHouseRefusalAlertState < ActiveRecord::Migration[8.1]

  def change
    add_column :settings, :eleven_labs_house_refused_at, :datetime
    add_column :settings, :eleven_labs_house_refusal_status, :string, limit: 64
    add_column :settings, :eleven_labs_house_refusal_alerted_user_ids, :jsonb, default: [], null: false
  end

end
