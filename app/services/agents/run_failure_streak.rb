module Agents
  # A resident's consecutive failed runs of one kind, newest first.
  #
  # kind: :conversation (the default) counts failed conversation runs back to
  # the last completed run of any kind: a completed wake or rhythm run shows
  # the runtime works, so it ends the streak too. Busy, lost, cancelled and
  # non-conversation failed runs are paged past: they neither count nor end it.
  #
  # kind: :scheduled counts failed wake and memory-aggregation runs back to
  # the last completed run of those kinds. A completed conversation run does
  # not end it: a resident can answer in rooms while every wake fails, and
  # that is the streak worth telling the owner about.
  #
  # A streak is a count and a start time, not a diagnosis.
  #
  # The scan is bounded. If it stops before reaching a completed run or the
  # start of the resident's history, the result is truncated: the count is a
  # lower bound, and there is no start time and no claim about the whole
  # streak's category.
  class RunFailureStreak

    BATCH = 200
    MAX_SCAN = 2_000

    # first_run_id is the oldest failure's id: the streak's identity, so a
    # notice can be latched to one streak however late its jobs arrive. Nil
    # when the streak is truncated (its start is not known). oldest_seen_id
    # is the oldest failure the scan did see, truncated or not: a run inside
    # this streak, never one before it.
    Result = Data.define(:count, :since, :categories, :truncated, :first_run_id, :oldest_seen_id, :providers) do
      def self.none = new(count: 0, since: nil, categories: [], truncated: false)

      def initialize(count:, since:, categories:, truncated:, first_run_id: nil, oldest_seen_id: nil, providers: [])
        super
      end

      # Only when every failure in a complete streak was a runtime that
      # couldn't be reached may the card say the runtime isn't starting.
      def runtime_unavailable?
        !truncated && count.positive? && categories.all?("runtime_unavailable")
      end

      # Every failure in the streak was the provider refusing the model, so
      # the card can say why instead of only counting.
      def model_unavailable?
        !truncated && count.positive? && categories.all?("model_unavailable")
      end

      # Every failure was the resident unable to pay for its model as set
      # up: refused before dispatch, or its house allowance refused a call.
      def needs_setup?
        !truncated && count.positive? &&
          categories.all? { |category| category.in?(AgentRuntimeInteraction::FailureReport::SETUP_CATEGORIES) }
      end

      # The one cause every failure in a complete streak shares, in the
      # house's safe words; nil when they differ, when it isn't known, or
      # when the scan stopped short of the streak's start.
      def cause
        return if truncated || count.zero? || categories.uniq.size != 1 || categories.first.in?(%w[unknown runtime_error])

        unique_providers = providers.compact.uniq
        provider = unique_providers.first if unique_providers.size == 1
        RunFailureNotice.cause_for(categories.first, provider: provider)
      end

      def as_card_json
        return if count < 2

        {
          count: count, since: (since&.iso8601 unless truncated), runtime_unavailable: runtime_unavailable?,
          model_unavailable: model_unavailable?, needs_setup: needs_setup?, cause: cause, capped: truncated
        }
      end
    end

    # The wake and memory-aggregation runs, filtered in SQL so that other
    # rows don't spend a scheduled scan's budget.
    def self.scheduled_scope(scope)
      scope.where("trigger_kind = 'wake' OR trigger_kind LIKE 'memory\\_aggregation\\_%'")
    end

    # through: reads the streak as it stood when that run finished.
    def self.call(agent, through: nil, kind: :conversation, batch: BATCH, max_scan: MAX_SCAN)
      counts = kind == :scheduled ? ->(run) { run.scheduled_run? } : ->(run) { run.trigger_kind == "conversation" }
      ends = kind == :scheduled ? ->(run) { run.scheduled_run? } : ->(_run) { true }
      scope = agent.agent_runtime_interactions.where.not(finished_at: nil)
      scope = scheduled_scope(scope) if kind == :scheduled
      scope = scope.where("(finished_at, id) <= (?, ?)", through.finished_at, through.id) if through
      failures = []
      scanned = 0
      cursor = nil
      bounded = false
      loop do
        page = cursor ? scope.where("(finished_at, id) < (?, ?)", *cursor) : scope
        rows = page.order(finished_at: :desc, id: :desc).limit(batch).to_a
        rows.each do |run|
          case run.streak_outcome
          when :success
            if ends.call(run)
              bounded = true
              break
            end
          when :failure
            failures << run if counts.call(run)
          end
        end
        # Fewer rows than asked for means the start of history was reached.
        bounded ||= rows.size < batch
        break if bounded

        scanned += rows.size
        break if scanned >= max_scan

        cursor = [ rows.last.finished_at, rows.last.id ]
      end
      truncated = !bounded
      Result.new(
        count: failures.size, since: (failures.last&.started_at unless truncated),
        categories: failures.map(&:failure_category), truncated: truncated,
        first_run_id: (failures.last&.id unless truncated), oldest_seen_id: failures.last&.id,
        providers: failures.map(&:provider)
      )
    end

  end
end
