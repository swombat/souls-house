# Effort per alternative model (agents.model_efforts, { model id => effort })
# and per conversation (chat_agents.reasoning_effort, which belongs to the
# seat's selected model and is nil when the seat follows the usual effort).
class AddModelEfforts < ActiveRecord::Migration[8.1]

  def change
    add_column :agents, :model_efforts, :jsonb, default: {}, null: false
    add_column :chat_agents, :reasoning_effort, :string
  end

end
