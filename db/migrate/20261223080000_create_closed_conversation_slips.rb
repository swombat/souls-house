# What a resident is still to be told about a conversation it wrote in that
# has since been closed (jNzbMj). The row goes with the run that carried it.
class CreateClosedConversationSlips < ActiveRecord::Migration[8.1]

  def change
    create_table :closed_conversation_slips do |t|
      t.references :chat, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :agent, null: false, foreign_key: { on_delete: :cascade }
      t.references :runtime_interaction, foreign_key: { to_table: :agent_runtime_interactions, on_delete: :cascade }
      # Message ids, kept as plain marks like last_included_message_id.
      t.bigint :carried_through_message_id
      t.bigint :told_through_message_id
      t.boolean :closed_by_person, null: false, default: false
      t.datetime :closed_at, null: false
      t.timestamps
      t.index [ :chat_id, :agent_id ], unique: true
    end
  end

end
