# Effort at three levels. agents.model_efforts is the resident's own, per
# alternative model ({ model id => effort }). room_model_defaults gains one, so
# a room can start a resident on a model, an effort, or both (a null model_id
# is the resident's own default). chat_agents.reasoning_effort is one
# conversation's; nil is the resident's usual effort.
class AddModelEfforts < ActiveRecord::Migration[8.1]

  def change
    add_column :agents, :model_efforts, :jsonb, default: {}, null: false
    add_column :chat_agents, :reasoning_effort, :string
    add_column :room_model_defaults, :reasoning_effort, :string
    change_column_null :room_model_defaults, :model_id, true
  end

end
