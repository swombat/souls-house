# A backup normally holds a resident for a minute or two. One whose outcome
# is unknown keeps its hold until the runner or an operator settles it, and a
# person's request held behind it would wait with nothing to say so. Checked
# when a backup's own deadline has passed since the wake was found held, and
# said once per held wake however often it was checked.
class BackupHoldNoticeJob < ApplicationJob

  def self.check_later(wake)
    wake_id = wake.id
    ActiveRecord.after_all_transactions_commit { set(wait: Backup::VmResident::DEADLINE).perform_later(wake_id) }
  end

  def perform(wake_id)
    wake = PendingWake.open.find_by(id: wake_id)
    return unless wake && Backup::VmResident.held?(wake.agent)

    chat = wake.chat
    chat.with_lock(PendingWake::DECISION_LOCK) do
      next unless wake.reload.released_at.nil? && wake.dropped_at.nil?
      # A wake that would be dropped at its release is not promised an answer.
      next if wake.lapse_reason
      # A resident's knock or a schedule has its own receipt; this is for people.
      next unless wake.sources.where.not(user_id: nil).includes(:message, :user).any? { |source| source.standing?(chat) }

      content = self.class.text(wake.agent)
      next if chat.messages.where(role: "system", content: content).where(created_at: wake.first_requested_at..).exists?

      chat.messages.create!(role: "system", content: content)
    end
  end

  def self.text(agent)
    "A backup of #{agent.name}'s computer is taking much longer than usual, so #{agent.name} hasn't answered yet. " \
      "Your request is kept and will go through when the backup ends. " \
      "If there is still no answer after #{(PendingWake::EXPIRY / 1.hour).to_i} hours, send it again."
  end

end
