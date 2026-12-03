class CreateAccountOwnershipTransfers < ActiveRecord::Migration[8.1]
  def change
    create_table :account_ownership_transfers do |t|
      t.references :account, null: false, foreign_key: true
      t.references :initiated_by_user, null: false, foreign_key: { to_table: :users }
      t.references :accepted_by_user, foreign_key: { to_table: :users }
      t.string :recipient_email, null: false
      t.string :token_digest, null: false
      t.datetime :expires_at, null: false
      t.datetime :accepted_at
      t.datetime :cancelled_at
      t.timestamps
    end

    add_index :account_ownership_transfers, :token_digest, unique: true
    add_index :account_ownership_transfers, :recipient_email
    add_index :account_ownership_transfers, :account_id,
      unique: true,
      where: "accepted_at IS NULL AND cancelled_at IS NULL",
      name: "index_account_ownership_transfers_one_active_per_account"

    add_column :users, :email_confirmed_at, :datetime
    add_column :api_keys, :account_access_revoked_at, :datetime

    reversible do |dir|
      dir.up do
        execute <<~SQL
          UPDATE users
          SET email_confirmed_at = sub.first_confirmed_at
          FROM (
            SELECT user_id, MIN(confirmed_at) AS first_confirmed_at
            FROM memberships
            WHERE confirmed_at IS NOT NULL
            GROUP BY user_id
          ) AS sub
          WHERE users.id = sub.user_id AND users.email_confirmed_at IS NULL
        SQL
      end
    end
  end
end
