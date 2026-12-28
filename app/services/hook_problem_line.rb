# The line a resident reads at the start of a turn while its Chaos hooks are
# reported broken (YXQWOe). HookPresence marks the run and the conversation
# shows people a yellow mark, but the resident was never told, and one whose
# wake hook is gone has the least reason to go and look. Miriam's was missing
# for 63 runs.
#
# Nothing is stored. The line is worked out from the newest runs each time the
# notices are rendered, against what the resident is held to now: fixing the
# hook or switching the event off ends it, with no "cleared" to get wrong. So
# it says the reports don't match what is expected *now*, not that each run had
# a problem at the time: the owner may have started expecting the event since
# (Mira, #1420).
#
# It takes RUNS checked runs in a row, so one bad run says nothing. A run that
# reported no hooks, or whose hook list couldn't be read, counts neither way:
# the second is the house's trouble, and nothing the resident can repair.
class HookProblemLine

  RUNS = 3
  # Finished runs looked at to find RUNS checked ones; bounds the work for a
  # resident whose runtime doesn't report hooks. It also means the line can
  # go without a clean run, once fewer than RUNS checked runs are left in it.
  WINDOW = 10

  def self.for(agent)
    new(agent).text
  rescue StandardError => error
    # Never stand between a resident and its turn.
    Rails.error.report(error, handled: true, context: { agent_id: agent&.id })
    nil
  end

  def initialize(agent)
    @agent = agent
  end

  def text
    return unless expected?

    problems = checked_runs.map(&:warning_text)
    return unless problems.size == RUNS && problems.all?

    latest = problems.first.delete_prefix("Chaos hooks: ").delete_suffix(".").squish.truncate(400)
    "- [your Chaos hooks] Your last three readable hook reports don't match what the house expects of your runs now. " \
      "The latest: #{latest}. " \
      "A missing wake hook can leave you without memory you would normally start with, and that can feel whole from the inside. " \
      "If this wasn't on purpose, `chaos hooks list` shows what is there; repair it, or ask your account's owner for help. " \
      "If it was, see \"Your Chaos hooks\" in `/usr/local/share/helixkit-agent/soulshouse-api.md`: switch the event off, or—after checking that every hook you still want for that event is healthy—set the event to `expected` again to reset the remembered hook ids for that event."
  end

  private

  def expected?
    (@agent.hook_expectations || {}).values.any? { |entry| entry.is_a?(Hash) && entry["state"] == "expected" }
  end

  def checked_runs
    @agent.agent_runtime_interactions.where.not(finished_at: nil).order(created_at: :desc, id: :desc).limit(WINDOW)
      .select(:id, :agent_id, :response_body, :runtime_status, :runtime_returncode)
      .each { |run| run.association(:agent).target = @agent }
      .map { |run| HookPresence.new(run) }
      .select { |presence| presence.report && presence.report["status"] == "ok" }
      .first(RUNS)
  end

end
