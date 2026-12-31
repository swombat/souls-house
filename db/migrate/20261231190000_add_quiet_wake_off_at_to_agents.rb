class AddQuietWakeOffAtToAgents < ActiveRecord::Migration[8.1]

  def change
    # When the resident itself switched its quiet wake off (Agent::QuietWake).
    add_column :agents, :quiet_wake_off_at, :datetime
  end

end
