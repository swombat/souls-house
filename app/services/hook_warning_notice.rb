# Tells an account's owner when a resident's Chaos hook warning has lasted a
# day, and once more when it clears (YXQWOe, 21 Dec 2026). HookPresence writes
# `hook_warning` on every run and the conversation shows a yellow mark, but
# that only reaches an owner who opens the house. Miriam's wake hook failed on
# 63 runs from 14 Dec with no notice of any kind.
#
# A streak is the resident's newest finished runs that reported their hooks,
# all carrying a warning: it runs back to the newest reported run with no
# warning. A run that reported nothing about hooks (an older Chaos build, a
# run that never reached the shim) is neither warned nor clean, so it can
# neither extend a streak nor end one. Hook A failing and then hook B is one
# streak: the resident's hooks have been wrong all along, and the email
# quotes the newest warning.
#
# It opens a notice once it spans at least a day and at least five runs, so
# one bad run or one bad hour mails nobody. One email per streak, as in
# ScheduledRunFailureNotice (#754): the audit row is written first and is the
# latch; the email is sent only after it commits. The cleared email goes only
# where an opening email went.
#
# Switching an event off ends the streak without claiming it was fixed: an
# owner who acknowledged a removal on purpose is not told it was repaired.
# The closing row records `switched_off` and no email is sent.
#
# Checked where the warning is written (after HookPresence.evaluate! on each
# finished run, and after an owner switches an event off), not on a timer.
# The email carries ids and statuses only, never a command or hook output:
# the same rule as the warning text it quotes.
class HookWarningNotice

  OPENED = "hook_warning_open".freeze
  CLEARED = "hook_warning_cleared".freeze
  MIN_SPAN = 24.hours
  MIN_RUNS = 5

  # The latest opened notice for this resident not closed by a cleared row.
  def self.open_notice(agent)
    ended = AuditLog.where(action: CLEARED, auditable: agent)
      .pluck(Arel.sql("data->>'notice_id'")).compact.map(&:to_i)
    AuditLog.where(action: OPENED, auditable: agent).where.not(id: ended).order(:id).last
  end

  # Never raises into the caller: the hook check must not stand between a run
  # and its result (jaMBVj).
  def self.observe!(agent)
    return unless agent

    new(agent).observe!
  rescue StandardError => error
    Rails.logger.warn "[HookWarningNotice] agent #{agent&.id}: #{error.class}: #{error.message}"
    nil
  end

  def initialize(agent)
    @agent = agent
  end

  def observe!
    @agent.with_lock do
      open = self.class.open_notice(@agent)
      clean = newest_clean
      if open
        off = switched_off(open)
        next unless off.any? || (clean && after?(clean, open.data&.dig("first_run_id")))

        cleared!(open, clean, off)
      end

      streak = current_streak(clean)
      opened!(streak) if streak && worth_saying?(streak) && !announced?(streak)
    end
  end

  private

  def reported
    @agent.agent_runtime_interactions.where.not(finished_at: nil)
      .where("response_body -> 'telemetry' -> 'hooks' IS NOT NULL")
  end

  def newest_clean
    reported.where("COALESCE(hook_warning, '') = ''").order(finished_at: :desc, id: :desc).first
  end

  def after?(run, other_id)
    other = other_id && AgentRuntimeInteraction.find_by(id: other_id)
    return true unless other

    ([ run.finished_at, run.id ] <=> [ other.finished_at, other.id ]).positive?
  end

  Streak = Data.define(:first, :newest, :count)

  def current_streak(clean)
    warned = reported.where("COALESCE(hook_warning, '') <> ''")
    warned = warned.where("(finished_at, id) > (?, ?)", clean.finished_at, clean.id) if clean
    # Switching an event off is a boundary too: warnings written before it
    # may name the event the owner has just acknowledged.
    warned = warned.where("finished_at > ?", last_switched_off_at) if last_switched_off_at
    count = warned.count
    return if count.zero?

    Streak.new(first: warned.order(:finished_at, :id).first, newest: warned.order(finished_at: :desc, id: :desc).first, count: count)
  end

  def worth_saying?(streak)
    streak.count >= MIN_RUNS && streak.newest.finished_at - streak.first.finished_at >= MIN_SPAN &&
      @agent.active? && !@agent.billing_held?
  end

  # This streak was opened before (and since closed): a late check can't
  # announce it again.
  def announced?(streak)
    AuditLog.where(action: OPENED, auditable: @agent).where("data->>'first_run_id' = ?", streak.first.id.to_s).exists?
  end

  def opened!(streak)
    emailed = @agent.account.owner.present?
    expected = HookPresence::EVENTS.select { |event| (@agent.hook_expectations || {}).dig(event, "state") == "expected" }
    row = AuditLog.create!(user: nil, account: @agent.account, action: OPENED, auditable: @agent,
      data: { first_run_id: streak.first.id, run_id: streak.newest.id, since: streak.first.finished_at.iso8601,
              count: streak.count, warning: streak.newest.hook_warning, events: expected, emailed: emailed })
    after_commit { ResidentHealthMailer.hook_warning_open(row).deliver_later } if emailed
  end

  def cleared!(open, clean, off)
    row = AuditLog.create!(user: nil, account: @agent.account, action: CLEARED, auditable: @agent,
      data: { notice_id: open.id, run_id: clean&.id, at: (off.any? ? Time.current : clean.finished_at).iso8601,
              reason: off.any? ? "switched_off" : "clean_run", switched_off: off })
    return if off.any?

    if open.data&.dig("emailed") == true && @agent.account.owner
      after_commit { ResidentHealthMailer.hook_warning_cleared(open, row).deliver_later }
    end
  end

  # Events that were expected when the notice opened and have been switched
  # off since.
  def switched_off(open)
    Array(open.data&.dig("events")).select do |event|
      (@agent.hook_expectations || {}).dig(event, "state") == "off"
    end
  end

  def last_switched_off_at
    return @last_switched_off_at if defined?(@last_switched_off_at)

    @last_switched_off_at = (@agent.hook_expectations || {}).values
      .filter_map { |entry| entry.is_a?(Hash) && entry["state"] == "off" && entry["at"].present? ? Time.iso8601(entry["at"]) : nil }.max
  end

  # See ScheduledRunFailureNotice#after_commit (Mira, #799 review).
  def after_commit(&block)
    ActiveRecord.after_all_transactions_commit(&block)
  end

end
