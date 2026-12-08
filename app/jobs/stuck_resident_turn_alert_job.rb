# Tells the house's site admins, by email, that a resident turn has entered
# state unknown: the runtime can't confirm the process stopped, so the turn
# holds its session until an operator proves containment and resolves it
# (ResidentTurn#resolve_after_containment!, docs/resident-concurrency.md).
#
# On 5 Dec 2026 Chris's container restarted mid-turn. Every wake for the
# next 44 hours was refused as "busy", which counts as neutral, and nothing
# told anyone (#1263). The lock is meant to need an operator; the operator
# has to know it exists.
#
# Queued by ResidentTurn#record_check! when a turn is first recorded
# unknown. The turn carries unknown_alert_pending until this job has told
# every site admin; while it is set, a later poll queues this job again
# (ResidentTurn::UNKNOWN_ALERT_RETRY_AFTER, at most
# UNKNOWN_ALERT_MAX_ATTEMPTS times), so a job that was never created or a
# send that failed is not the end of it. Each site admin is told once: who
# has been told is kept on the turn (completion_context
# ["unknown_alerted_user_ids"]), recorded only after that recipient's send
# succeeds.
class StuckResidentTurnAlertJob < ApplicationJob

  queue_as :default
  # One run per turn at a time: the poll can queue this again while an
  # earlier run is sending, and two runs reading the same told list would
  # email every site admin twice (Reed).
  limits_concurrency to: 1, key: ->(turn_id) { "stuck-resident-turn-alert-#{turn_id}" }
  discard_on ActiveRecord::RecordNotFound

  TOLD_KEY = "unknown_alerted_user_ids".freeze

  # The same people User#site_admin answers true for: the flag on the user,
  # or a confirmed membership of an enabled site-admin account.
  def self.recipients
    by_account = Membership.confirmed.joins(:account).merge(Account.enabled).where(accounts: { is_site_admin: true }).select(:user_id)
    User.where(is_site_admin: true).or(User.where(id: by_account)).order(:id).to_a
  end

  def perform(turn_id)
    turn = ResidentTurn.find(turn_id)
    # Resolved, or back to a state the runtime confirmed, before the job ran.
    return unless turn.state == "unknown" && !turn.finished_at?

    failed = false
    self.class.recipients.each do |user|
      next if Array(turn.reload.completion_context[TOLD_KEY]).include?(user.id)

      ResidentHealthMailer.turn_outcome_unknown(turn, user).deliver_now
      record_told(turn, user)
    rescue StandardError => error
      failed = true
      Rails.logger.error("[StuckResidentTurnAlertJob] emailing user #{user.id} about turn #{turn.id} failed: #{error.class}")
    end
    # Owed until every recipient is told; the next due poll queues it again.
    settle(turn) unless failed
  end

  private

  def settle(turn)
    turn.with_lock do
      turn.update!(completion_context: turn.completion_context.merge("unknown_alert_pending" => false))
    end
  end

  def record_told(turn, user)
    turn.with_lock do
      told = Array(turn.completion_context[TOLD_KEY]) | [ user.id ]
      turn.update!(completion_context: turn.completion_context.merge(TOLD_KEY => told))
    end
  end

end
