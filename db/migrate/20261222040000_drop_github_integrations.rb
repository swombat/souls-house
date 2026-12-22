# The commit-sharing GitHub integration of February 2026. Its only reader was
# the inline prompt, retired on 5 September; residents reach GitHub through
# service connections and repository watches.
class DropGithubIntegrations < ActiveRecord::Migration[8.1]

  def change
    drop_table :github_integrations do |t|
      t.references :account, null: false, foreign_key: true, index: { unique: true }
      t.text :access_token
      t.string :github_username
      t.string :repository_full_name
      t.jsonb :recent_commits, default: []
      t.datetime :commits_synced_at
      t.boolean :enabled, default: true, null: false
      t.timestamps
    end
  end

end
