class AddGuestFieldTranscriptsToAccounts < ActiveRecord::Migration[8.1]

  def change
    add_column :accounts, :guest_field_transcripts_enabled, :boolean, null: false, default: true
  end

end
