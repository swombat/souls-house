# A backup normally holds a resident for a minute or two. One whose outcome
# is unknown keeps its hold until the runner or an operator settles it, and a
# person's request held behind it would wait with nothing to say so. Checked
# once per held wake, when a backup's own deadline has passed.
class BackupHoldNoticeJob < ApplicationJob

  def self.check_later(wake)
    ActiveRecord.after_all_transactions_commit do
      set(wait: Backup::VmResident::DEADLINE).perform_later(wake.id)
    end
  end

  def perform(wake_id)
    wake = PendingWake.open.find_by(id: wake_id)
    return unless wake && Backup::VmResident.held?(wake.agent)
    # A resident's knock or a schedule has its own receipt; this is for people.
    return unless wake.sources.where.not(user_id: nil).exists?

    wake.chat.with_lock(PendingWake::DECISION_LOCK) do
      next unless wake.reload.released_at.nil? && wake.dropped_at.nil? && wake.standing_source?

      wake.chat.messages.create!(role: "system", content: self.class.text(wake.agent))
    end
  end

  def self.text(agent)
    "#{agent.name} hasn't answered yet because a backup of its computer is taking much longer than usual. " \
      "Your message is kept, and #{agent.name} will answer when the backup ends. " \
      "If there is still no answer after #{(PendingWake::EXPIRY / 1.hour).to_i} hours, send it again."
  end

end
