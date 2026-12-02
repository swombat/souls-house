# Paid models a conversation can select (jNyPne): the resident's list of
# them, the owner's separate opt-in on the fallback policy, and, on each paid
# call, what it was for, which run made it and which provider answered.
class AddPaidModelSelection < ActiveRecord::Migration[8.1]

  def change
    add_column :agents, :paid_model_ids, :jsonb, default: [], null: false

    add_column :resident_fallback_policies, :paid_selection_enabled, :boolean, default: false, null: false
    add_reference :resident_fallback_policies, :paid_selection_enabled_by_user, foreign_key: { to_table: :users }
    add_column :resident_fallback_policies, :paid_selection_enabled_at, :datetime

    add_column :resident_fallback_calls, :purpose, :string, default: "fallback", null: false
    add_reference :resident_fallback_calls, :agent_runtime_interaction,
      foreign_key: { on_delete: :nullify }
    add_column :resident_fallback_calls, :upstream_provider, :string
    add_check_constraint :resident_fallback_calls, "purpose IN ('fallback', 'selection')", name: "fallback_calls_purpose"
  end

end
