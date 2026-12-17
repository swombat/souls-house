# Executed inside the current web container, with parameters on stdin via ENV.
# stdout is private to the host worker. Only explicitly projected fields leave it.
#
# Two steps, so the house-wide turn gate is held for milliseconds, not for a
# whole container restart (it used to be, which made every roll serial and
# held up every turn in the house while any one resident restarted):
#   1. Under the turn gate: is the resident idle? If so set its roll hold
#      (runtime_roll_started_at). Turn admission skips a held resident, so a
#      turn that arrives now is queued and waits; it is not cancelled.
#   2. Under the resident's own row lock only: recreate on the new image,
#      check mounts, version and ledger, then clear the hold.
# A roll that fails switches the resident off (as before) and clears the
# hold. A worker that dies mid-roll leaves the hold set: its turns keep
# waiting until an operator looks, which is the held-for-review rule.
#
# A roll that has passed every check is not a failed roll (16 Dec: a
# deadlock on the very last write switched a healthy resident off). Once
# verified, a deadlock or lock timeout on that write is retried in its own
# transaction, and the dispatch that follows can't fail the roll at all.
require "open3"
require "json"

# Backup::AgentRestic::QUIESCE_LOCK; HostDeployRestartTest holds it from
# there, so a mismatch fails that test.
QUIESCE_LOCK = 1_936_155_243 unless defined?(QUIESCE_LOCK)
# Tries at the restore write after a verified roll's transaction was rolled
# back by a deadlock or lock timeout. Past these, the roll fails as before.
RESTORE_TRIES = 3 unless defined?(RESTORE_TRIES)

a = Agent.find(Integer(ENV.fetch("DEPLOY_RESIDENT_ID")))
target = ENV.fetch("DEPLOY_RESIDENT_IMAGE")
expected_version = ENV.fetch("DEPLOY_CHAOS_VERSION")

inspect_mounts = -> {
  out, _err, status = Open3.capture3("docker", "inspect", "--format", "{{json .Mounts}}", a.container_name)
  raise "Cannot inspect mounts" unless status.success?
  JSON.parse(out).map { |m| [m.fetch("Type"), m["Name"], m.fetch("Source"), m.fetch("Destination")] }.sort
}
idle = -> {
  next false if ResidentTurn.pending.where(agent: a).exists?
  next false if AgentRuntimeInteraction.where(agent: a, finished_at: nil)
    .where.not(execution_state: [nil, "queued"]).exists?
  # Idle only on pgrep's own answer from inside the container (#765). Its
  # exit is shifted by 10, so 11 means it ran and found no chaos. A Docker
  # failure (a paused or missing container) exits 1 or 125-127 and counts as
  # busy; bare `pgrep` used to read a paused container's 1 as idle.
  _out, _err, status = Open3.capture3("docker", "exec", a.container_name, "sh", "-c", 'pgrep -x chaos >/dev/null; exit $(($? + 10))')
  status.exitstatus == 11
}

held = false
changed = false
verified = false
old = nil
backup_holds = Class.new(StandardError)
restore_failed = Class.new(StandardError)
result = nil
begin
  gate_started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  Agent.transaction do
    # Same gate as enqueue!/admit!, held only for the check and the hold.
    Agent.connection.execute("SET LOCAL lock_timeout = '5s'")
    Agent.connection.execute("SELECT pg_advisory_xact_lock(1936680308, 1)")
    # NOWAIT: never sit on the gate behind another writer of this row (a
    # recreate elsewhere holds it for a whole restart). Answers busy instead.
    a.lock!("#{Agents::Sandbox::ROW_LOCK} NOWAIT")
    if a.container_image == target
      result = {result: "current", id: a.id}
    elsif a.runtime_roll_started_at?
      # Another roll's hold (or one a dead worker left): never take it over.
      result = {result: "held", id: a.id}
    elsif !idle.call
      result = {result: "busy", id: a.id}
    else
      a.update!(runtime_roll_started_at: Time.current)
      held = true
    end
  end
  result ||= begin
    gate_seconds = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - gate_started).round(3)
    begin
      # requires_new: a real transaction in production either way, but under
      # a test's transaction it is a savepoint, so a rollback here is real
      # there too (the image the retry must write back depends on it).
      Agent.transaction(requires_new: true) do
        Agent.connection.execute("SET LOCAL lock_timeout = '5s'")
        # External Docker/HTTP work is idle-in-transaction from PostgreSQL's view.
        # Bound its hold even if the host loses its docker-exec connection.
        Agent.connection.execute("SET LOCAL idle_in_transaction_session_timeout = '90s'")
        # Not FOR UPDATE: a turn queued for this resident meanwhile must be able
        # to insert (its foreign key takes KEY SHARE) while holding the gate.
        a.lock!(Agents::Sandbox::ROW_LOCK)
        # The backup's lock (#765): a resident its backup holds paused is not
        # recreated, and no backup pauses it until this transaction ends. The
        # key is written here, not read from Backup::AgentRestic, so this script
        # also runs against a web container from before the lock existed.
        unless Agent.connection.select_value("SELECT pg_try_advisory_xact_lock(#{QUIESCE_LOCK}, #{Integer(a.id)})")
          raise backup_holds
        end
        before = inspect_mounts.call
        old = a.attributes.slice("active", "paused", "container_image")
        # The host retains this before starting; no private files or memory read.
        changed = true
        a.update!(active: true, paused: true, container_image: target)
        Agents::Sandbox.new(a).recreate!
        raise "Mounts changed" unless before == inspect_mounts.call
        out, _err, version_status = Open3.capture3("docker", "exec", a.container_name, "chaos", "--version")
        raise "Wrong Chaos version" unless version_status.success? && out.strip == expected_version
        receipt = ChaosTriggerClient.new(Agents::Endpoint.url_for(a), a.trigger_bearer_token)
          .turn_status(SecureRandom.uuid)
        raise "Ledger unavailable" unless receipt[:status] == 404 && receipt.dig(:body, "ledger_id").present?
        verified = true
        a.update!(active: old.fetch("active"), paused: old.fetch("paused"), runtime_roll_started_at: nil)
      end
    rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout => error
      raise unless verified
      # The rollback took this transaction's first write with it, so the row
      # says the old image while the container already runs the new one:
      # the retry writes the image too, not only the availability.
      tries = 0
      begin
        tries += 1
        Agent.transaction(requires_new: true) do
          Agent.connection.execute("SET LOCAL lock_timeout = '5s'")
          a.reload.update!(active: old.fetch("active"), paused: old.fetch("paused"),
            container_image: target, runtime_roll_started_at: nil)
        end
      rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout => error
        # Past the tries, a failed roll: switched off, image read from Docker.
        raise restore_failed, "Restore write failed after #{tries} tries (#{error.class})" if tries >= RESTORE_TRIES
        sleep(0.2 * tries)
        retry
      end
    end
    # Committed: the resident is on the new image and its availability and
    # hold are restored. Nothing after this line can fail the roll, so the
    # rescue below must not switch it off or touch the hold (a broken pipe at
    # `puts`, or a reporter that raises, used to do both).
    changed = false
    held = false
    report = lambda do |error|
      Rails.error.report(error, handled: true, context: {resident_id: a.id})
    rescue StandardError
      nil
    end
    # Waiting turns can go now. The roll is done and verified whatever
    # happens here: a dispatch that fails is reported, never a switch-off,
    # and the recurring dispatch admits the waiting turns within seconds.
    dispatch_error = begin
      if ResidentTurnDispatchJob.perform_later
        nil
      else
        report.call(RuntimeError.new("ResidentTurnDispatchJob not enqueued"))
        "not enqueued"
      end
    rescue StandardError => error
      report.call(error)
      error.class.name
    end
    {result: "healthy", id: a.id, gate_seconds: gate_seconds, dispatch_error: dispatch_error}.compact
  end
  result[:gate_seconds] ||= (Process.clock_gettime(Process::CLOCK_MONOTONIC) - gate_started).round(3)
  puts result.to_json
rescue ActiveRecord::LockWaitTimeout, backup_holds
  raise if changed
  a.reload.update!(runtime_roll_started_at: nil) if held
  puts({result: "busy", id: a.id}.to_json)
rescue StandardError
  # DB rollback cannot roll back a container or runtime schema. Don't silently
  # boot an older binary against potentially migrated data.
  if changed
    actual, _err, inspected = Open3.capture3("docker", "inspect", "--format", "{{.Config.Image}}", a.container_name)
    attributes = {active: false, paused: true, runtime_roll_started_at: nil}
    attributes[:container_image] = actual.strip if inspected.success? && !actual.strip.empty?
    a.reload.update!(attributes)
    # Say so to the resident's people, with an audit entry (#641). A notice
    # that fails must not hide the roll's own failure.
    begin
      ResidentSwitchedOffNotice.switched_off!(a, image: target)
    rescue StandardError
      nil
    end
  elsif held
    a.reload.update!(runtime_roll_started_at: nil)
  end
  raise
end
