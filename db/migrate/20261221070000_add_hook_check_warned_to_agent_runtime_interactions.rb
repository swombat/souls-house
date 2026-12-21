# What HookPresence's own check of a run found (YXQWOe, Mira's reviews of
# #1420): null until the check has run, then whether it warned. Written in the
# same update as `hook_warning`, so a run whose check hasn't run yet, or
# raised, is "not checked" rather than looking clean; and never rewritten by a
# recheck, so switching an event off moves the yellow mark without making a
# warned run look clean. HookWarningNotice reads only this.
#
# Runs from the last 30 days that reported their hooks are backfilled from
# their mark, so a streak open at deploy starts where it really started. That
# is an approximation: it can't tell an old check that raised from a clean
# one, nor a mark an earlier switch-off rewrote from a run that was clean.
class AddHookCheckWarnedToAgentRuntimeInteractions < ActiveRecord::Migration[8.1]

  disable_ddl_transaction!

  def up
    add_column :agent_runtime_interactions, :hook_check_warned, :boolean unless column_exists?(:agent_runtime_interactions, :hook_check_warned)
    execute <<~SQL.squish
      UPDATE agent_runtime_interactions SET hook_check_warned = (COALESCE(hook_warning, '') <> '')
      WHERE hook_check_warned IS NULL AND finished_at IS NOT NULL AND finished_at > now() - interval '30 days'
        AND jsonb_typeof(response_body -> 'telemetry' -> 'hooks') = 'object'
    SQL
    add_index :agent_runtime_interactions, [ :agent_id, :finished_at, :id ], where: "hook_check_warned IS NOT NULL",
      name: "idx_runtime_interactions_hook_checked", algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :agent_runtime_interactions, name: "idx_runtime_interactions_hook_checked", algorithm: :concurrently, if_exists: true
    remove_column :agent_runtime_interactions, :hook_check_warned
  end

end
