# A phone registers itself from inside the app (eVwpdj): no minting resident,
# no residents at enrolment, and one device per installation per account.
class AddPhoneInstallationsToCompanionDevices < ActiveRecord::Migration[8.1]

  def change
    change_column_null :companion_enrollment_grants, :minting_agent_id, true
    add_column :companion_enrollment_grants, :installation_digest, :string, limit: 64
    add_column :companion_enrollment_grants, :readd, :boolean, default: false, null: false
    add_column :companion_devices, :installation_digest, :string, limit: 64
    # Why a device was revoked: nil for the owner's own removal (and every
    # device revoked before this column), "superseded" when another person
    # enrolled the same phone installation.
    add_column :companion_devices, :revoke_reason, :string, limit: 16
    add_index :companion_devices, %i[account_id installation_digest], unique: true,
      where: "revoked_at IS NULL AND installation_digest IS NOT NULL",
      name: "index_companion_devices_one_live_phone_per_installation"
    add_index :companion_devices, :installation_digest, where: "installation_digest IS NOT NULL"
  end

end
