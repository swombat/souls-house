# A person who deletes their own account leaves a tombstone User row
# (deleted_at), so the messages, audit entries and history that point at
# them stay whole. An account they were the last owner of is kept, its
# residents asleep, and marked for the operator (owner_deleted_at).
class AddSelfServeAccountDeletion < ActiveRecord::Migration[8.1]

  def change
    add_column :users, :deleted_at, :datetime
    add_column :accounts, :owner_deleted_at, :datetime
  end

end
