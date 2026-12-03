# The resident whose knock, ask-all or tagged post reserved a run. The wake's
# kinds say only "peer"; this says which resident, so a resident knocking
# itself can be told apart from another resident waking it (the Costs tab's
# "What woke it", YgVGQJ). Nullified if that resident is deleted.
class AddRequestedByAgentToAgentRuntimeInteractions < ActiveRecord::Migration[8.1]

  def change
    add_reference :agent_runtime_interactions, :requested_by_agent,
      foreign_key: { to_table: :agents, on_delete: :nullify }, index: { where: "requested_by_agent_id IS NOT NULL" }
  end

end
