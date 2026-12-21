# When HookPresence finished checking a run (YXQWOe, Mira's review of #1420).
# Written in the same update as `hook_warning`, so a finished run whose check
# hasn't run yet, or raised, is "not checked" rather than looking clean.
# HookWarningNotice reads only checked runs.
#
# Runs from the last 30 days that reported their hooks are backfilled as
# checked at their finish: their warning column was written by the same
# evaluation, so a streak open at deploy starts where it really started.
class AddHookCheckedAtToAgentRuntimeInteractions < ActiveRecord::Migration[8.1]

  disable_ddl_transaction!

  def up
    add_column :agent_runtime_interactions, :hook_checked_at, :datetime unless column_exists?(:agent_runtime_interactions, :hook_checked_at)
    execute <<~SQL.squish
      UPDATE agent_runtime_interactions SET hook_checked_at = finished_at
      WHERE hook_checked_at IS NULL AND finished_at IS NOT NULL AND finished_at > now() - interval '30 days'
        AND jsonb_typeof(response_body -> 'telemetry' -> 'hooks') = 'object'
    SQL
    add_index :agent_runtime_interactions, [ :agent_id, :finished_at, :id ], where: "hook_checked_at IS NOT NULL",
      name: "idx_runtime_interactions_hook_checked", algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :agent_runtime_interactions, name: "idx_runtime_interactions_hook_checked", algorithm: :concurrently, if_exists: true
    remove_column :agent_runtime_interactions, :hook_checked_at
  end

end
