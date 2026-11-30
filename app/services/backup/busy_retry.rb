module Backup
  # A resident that is busy when its backup comes round is never interrupted.
  # Until 19 Nov 2026 (#1029) that attempt also left nothing behind: the
  # nightly run logged ResidentBusy and moved on, no row was written and no
  # one came back, so only the freshness check could notice, a day late
  # (Lume, 18 Nov: a rhythm run from 04:00:13 to 04:23:26Z covered the 04:00
  # run). Now each busy attempt writes a row that says so (ok: false, so
  # nothing counts it as a backup) and queues another try, a few times over
  # the next two hours.
  #
  # The retry is queued before the row is written, and the row names the
  # job. A row is not proof that a retry is owed to someone (Mira, #1036):
  # only a queued job that has neither run nor failed is. If the queue
  # refuses the job, the row says so and claims nothing.
  module BusyRetry

    ATTEMPTS = 6
    WAIT = 20.minutes
    PREFIX = "Skipped: resident busy".freeze
    LAST = "no more tries tonight".freeze
    JOB = /\[retry job ([0-9a-f-]{36})\]\z/

    # The span a night's retries cover. A retry finds an ok backup taken
    # within it (a catch-up, or another path) and stands down.
    def self.window = WAIT * ATTEMPTS

    def self.record!(agent, error, attempt:)
      attempt = attempt.to_i.clamp(1, ATTEMPTS)
      note = "#{PREFIX} (#{error.message}); attempt #{attempt} of #{ATTEMPTS}, "
      note += if attempt >= ATTEMPTS
        LAST
      else
        job = enqueue(agent, attempt + 1)
        job ? "next try in #{WAIT.in_minutes.to_i} minutes [retry job #{job.job_id}]" : "the next try could not be queued"
      end
      AgentBackupSnapshot.create!(agent: agent, restic_snapshot_id: "unknown", taken_at: Time.current, ok: false,
        stderr_tail: note)
    end

    def self.enqueue(agent, attempt)
      job = AgentResticJob.set(wait: WAIT).perform_later(agent.id, busy_attempt: attempt)
      job if job && job.successfully_enqueued? != false
    rescue StandardError => error
      Rails.logger.error("Backup retry for agent #{agent.id} could not be queued: #{error.class}")
      nil
    end

    # Whether this skip row still stands for owed work: it was the last try,
    # or the retry it names is queued and has neither run nor failed.
    def self.owed?(row)
      return true if row.stderr_tail.to_s.include?(LAST)

      job_id = row.stderr_tail.to_s[JOB, 1]
      job_id.present? && retry_pending?(job_id)
    end

    def self.retry_pending?(job_id)
      SolidQueue::Job.where(active_job_id: job_id, finished_at: nil).where.missing(:failed_execution).exists?
    end

    # The ids among agent_ids whose busy retry is due around `at`: queued,
    # neither run nor failed, and scheduled from `grace` before `at` to
    # `lead` after it. The grace covers a due job a worker hasn't reached yet
    # (30 Nov 2026: the 04:50:00 retry ran at 04:50:50, and a stalled-thread
    # wake at 04:50:03 had made Lume busy for it); bounding it keeps an
    # abandoned job from holding anything for long. A resident already backed
    # up inside the night's window is left out: its retry stands down without
    # needing it idle (caught_up?).
    def self.due_around(agent_ids, at:, lead:, grace:)
      agent_ids = Array(agent_ids).compact.uniq
      return [] if agent_ids.empty?

      rows = AgentBackupSnapshot.where(agent_id: agent_ids, ok: false)
        .where("stderr_tail LIKE ?", "#{PREFIX}%")
        .where(taken_at: (at - window)..at)
        .pluck(:agent_id, :stderr_tail)
      jobs = rows.filter_map { |agent_id, tail| (job_id = tail.to_s[JOB, 1]) && [ job_id, agent_id ] }.to_h
      return [] if jobs.empty?

      backed_up = AgentBackupSnapshot.where(agent_id: jobs.values, ok: true)
        .where(taken_at: (at - window)..at).distinct.pluck(:agent_id).to_set
      pending = pending_between(jobs.keys, (at - grace)..(at + lead))
      pending.filter_map { |job_id| jobs[job_id] }.uniq.reject { |agent_id| backed_up.include?(agent_id) }
    end

    # Of these retry job ids, the ones still queued (not run, not failed) and
    # scheduled within range. One query on the queue database.
    def self.pending_between(job_ids, range)
      SolidQueue::Job.where(active_job_id: job_ids, finished_at: nil, scheduled_at: range)
        .where.missing(:failed_execution).pluck(:active_job_id)
    end

    def self.caught_up?(agent)
      agent.agent_backup_snapshots.where(ok: true).where("taken_at >= ?", window.ago).exists?
    end

  end
end
