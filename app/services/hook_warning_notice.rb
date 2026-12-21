# Tells an account's owner when a resident's Chaos hook warning has lasted a
# day, and once more when it clears (YXQWOe, 21 Dec 2026). HookPresence writes
# `hook_warning` on every run and the conversation shows a yellow mark, but
# that only reaches an owner who opens the house. Miriam's wake hook failed on
# 63 runs from 14 Dec with no notice of any kind.
#
# A streak is the resident's newest checked runs, all warned by their own
# check: it runs back to the newest checked run whose check found nothing. That
# result is `hook_check_warned`, written once with the run's mark; a recheck
# after a switch-off moves the yellow mark but never this. A run with no
# report, one whose check raised, or one still between its finish and its
# check is neither warned nor clean: it can't extend a streak or end one
# (Mira, #1420). Hook A failing and then hook B is one
# streak: the resident's hooks have been wrong all along, and the email
# quotes the newest warning.
#
# It opens a notice once it spans at least a day and at least five runs, so
# one bad run or one bad hour mails nobody. One email per streak, as in
# ScheduledRunFailureNotice (#754): the audit row is written first and is the
# latch; the email is sent only after it commits. The cleared email goes only
# where an opening email went.
#
# Switching off every event the notice warned about ends it without claiming
# it was fixed: an owner who acknowledged a removal on purpose is not told it
# was repaired. The closing row records `switched_off` and no email is sent.
# A switch-off is also a boundary for the next streak (Reed, #1420): warnings
# from before it may name the event just acknowledged, and a different hook
# still failing afterwards is a new streak counted from the switch.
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

  # Called after a run is checked (`run`), and after an owner switches an
  # event off (no run). Never raises into the caller: the hook check must not
  # stand between a run and its result (jaMBVj). Errors are reported, not
  # only logged, so a test sees them (Reed, #1420).
  def self.observe!(agent, run: nil)
    return unless agent
    # The healthy path stays cheap: a clean run with nothing open decides
    # nothing (Reed, #1420).
    return if run && run.hook_check_warned == false && open_notice(agent).nil?

    new(agent).observe!
  rescue StandardError => error
    Rails.error.report(error, handled: true, context: { agent_id: agent&.id })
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
        next unless off.any? || (clean && after_opening?(clean, open))

        cleared!(open, clean, off)
      end

      streak = current_streak(clean)
      opened!(streak) if streak && worth_saying?(streak) && !announced?(streak)
    end
  end

  private

  def checked
    @agent.agent_runtime_interactions.where.not(finished_at: nil).where.not(hook_check_warned: nil)
  end

  def newest_clean
    checked.where(hook_check_warned: false).order(finished_at: :desc, id: :desc).first
  end

  # A clean run counts against an open notice only if it finished after the
  # streak's first warned run. If that run is gone, after the stored start;
  # with neither, never (Reed, #1420): no "cleared" from a run older than the
  # problem.
  def after_opening?(run, open)
    first = AgentRuntimeInteraction.find_by(id: open.data&.dig("first_run_id"))
    return ([ run.finished_at, run.id ] <=> [ first.finished_at, first.id ]).positive? if first

    since = open.data&.dig("since")
    since.present? && run.finished_at > Time.iso8601(since)
  end

  Streak = Data.define(:first, :newest, :count)

  def current_streak(clean)
    warned = checked.where(hook_check_warned: true)
    warned = warned.where("(finished_at, id) > (?, ?)", clean.finished_at, clean.id) if clean
    warned = warned.where("finished_at > ?", switch_boundary) if switch_boundary
    count = warned.count
    return if count.zero?

    Streak.new(first: warned.order(:finished_at, :id).first, newest: warned.order(finished_at: :desc, id: :desc).first, count: count)
  end

  # The latest switch-off: from each expectation's `off_at`, which survives
  # switching the event back on, and from the durable switched-off rows.
  # Expectations written before `off_at` existed have only `at`, to the
  # second, so the whole of that second counts as before the switch.
  def switch_boundary
    return @switch_boundary if defined?(@switch_boundary)

    durable = AuditLog.where(action: CLEARED, auditable: @agent).where("data->>'reason' = 'switched_off'")
      .pluck(Arel.sql("data->>'at'")).compact.map { |at| Time.iso8601(at) }
    live = (@agent.hook_expectations || {}).values.filter_map do |entry|
      next unless entry.is_a?(Hash)

      if entry["off_at"].present? then Time.iso8601(entry["off_at"])
      elsif entry["state"] == "off" && entry["at"].present? then Time.iso8601(entry["at"]) + 1.second
      end
    end
    @switch_boundary = (durable + live).max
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
    row = AuditLog.create!(user: nil, account: @agent.account, action: OPENED, auditable: @agent,
      data: { first_run_id: streak.first.id, run_id: streak.newest.id, since: streak.first.finished_at.iso8601(6),
              count: streak.count, warning: streak.newest.hook_warning, events: warned_events(streak.newest),
              emailed: emailed })
    after_commit { ResidentHealthMailer.hook_warning_open(row).deliver_later } if emailed
  end

  # The events the newest warning is about, not every expected event (Reed,
  # #1420): switching off an unrelated event must not end this notice.
  def warned_events(run)
    presence = HookPresence.new(run)
    presence.report ? presence.expected_events.select { |event| presence.problems_for(event).any? } : []
  end

  def cleared!(open, clean, off)
    switched = off.any?
    row = AuditLog.create!(user: nil, account: @agent.account, action: CLEARED, auditable: @agent,
      data: { notice_id: open.id, run_id: (clean.id unless switched),
              at: (switched ? Time.current : clean.finished_at).iso8601(6),
              reason: switched ? "switched_off" : "clean_run", switched_off: off })
    return if switched

    if open.data&.dig("emailed") == true && @agent.account.owner
      after_commit { ResidentHealthMailer.hook_warning_cleared(open, row).deliver_later }
    end
  end

  # Every event the notice warned about is switched off now. Empty unless all
  # are: one acknowledged, another still failing, keeps the notice open.
  def switched_off(open)
    events = Array(open.data&.dig("events"))
    return [] if events.empty?

    states = events.map { |event| (@agent.hook_expectations || {}).dig(event, "state") }
    states.all?("off") ? events : []
  end

  # See ScheduledRunFailureNotice#after_commit (Mira, #799 review).
  def after_commit(&block)
    ActiveRecord.after_all_transactions_commit(&block)
  end

end
