class VmBackup < ApplicationRecord

  belongs_to :agent
  belongs_to :runner_command
  belongs_to :agent_backup_snapshot, optional: true

  validates :state, inclusion: { in: %w[pending verified failed] }
  scope :holding, -> { where(released_at: nil) }

  # Requests that arrived while the backup held the resident were kept
  # (Agent::RuntimeAvailability::HeldForBackup). Every way of letting go
  # writes released_at, so every way of letting go asks for them.
  after_update_commit -> { PendingWake.release_held_for!(agent) }, if: -> { saved_change_to_released_at? && released_at? }

end
