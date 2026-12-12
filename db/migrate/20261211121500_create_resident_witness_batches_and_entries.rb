class CreateResidentWitnessBatchesAndEntries < ActiveRecord::Migration[8.1]

  def change
    create_table :resident_witness_batches do |t|
      t.date :day, null: false
      t.jsonb :calendar_state, null: false, default: {}
      t.string :state, null: false, default: "pending"
      t.jsonb :sealed_digests, null: false, default: []
      t.datetime :sealed_at
      t.timestamps
    end
    add_index :resident_witness_batches, :day, unique: true

    create_table :resident_witness_entries do |t|
      t.references :resident_witness_batch, null: false, foreign_key: { on_delete: :cascade }
      t.references :agent, null: false, foreign_key: { on_delete: :cascade }
      t.string :digest, null: false, limit: 64
      t.binary :proof
      t.timestamps
    end
    add_index :resident_witness_entries,
      [ :resident_witness_batch_id, :agent_id ], unique: true,
      name: "index_resident_witness_entries_on_batch_and_agent"
    add_index :resident_witness_entries,
      [ :resident_witness_batch_id, :digest ], unique: true,
      name: "index_resident_witness_entries_on_batch_and_digest"
    add_index :resident_witness_entries, [ :agent_id, :digest, :resident_witness_batch_id ],
      name: "index_resident_witness_entries_for_agent_digest"
    add_check_constraint :resident_witness_entries,
      "digest ~ '^[0-9a-f]{64}$'", name: "resident_witness_entries_digest_format"
  end

end
