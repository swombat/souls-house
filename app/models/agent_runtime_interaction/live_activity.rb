module AgentRuntimeInteraction::LiveActivity

  extend ActiveSupport::Concern

  TERMINAL_STATES = %w[completed failed timed_out cancelled busy outcome_unknown].freeze
  PREPARATION_WINDOW = 10.minutes
  RELEASE_GRACE = 10.minutes
  REPORT_FRESHNESS = 30.seconds
  # A run whose turn ended this long ago, still reporting but not finished,
  # is shown as "exit not confirmed". A diagnostic only: it does not finish,
  # kill or retry the run; the deadline and a late terminal result still rule.
  EXIT_UNCONFIRMED_AFTER = 10.minutes
  TURN_ENDED_KEY = "turn_ended_at"

  included do
    has_many :agent_runtime_attempts, dependent: :destroy
    has_many :linked_messages, class_name: "Message", foreign_key: :runtime_interaction_id, dependent: :nullify
    attr_accessor :enqueue_dispatch
    belongs_to :message_dispatch, optional: true
    has_one :released_pending_wake, class_name: "PendingWake", foreign_key: :released_interaction_id, inverse_of: :released_interaction
    has_many :message_handoffs, foreign_key: :runtime_interaction_id, inverse_of: :runtime_interaction
    after_create_commit :enqueue_live_dispatch, if: :enqueue_dispatch
  end

  class_methods do
    def live_activity_enabled?
      ENV.fetch("SOULSHOUSE_LIVE_ACTIVITY", "1") != "0"
    end

    # A deadline (a message dispatch's expiry) caps the preparation window, so
    # a run reserved late cannot start later than its request allowed.
    # The locks are a wake decision's (PendingWake::DECISION_LOCK): a release
    # already holds both rows at that strength when it reserves.
    def reserve!(agent:, chat:, enqueue: false, response_chain_agent_ids: [], message_dispatch: nil, deadline: nil, follow_through_of: nil,
      stalled_thread_sweep: nil, provider_retry_of: nil, wake_source_kinds: [], requested_by_user: nil, requested_by_agent: nil, requested_at: nil)
      chat.with_lock(PendingWake::DECISION_LOCK) do
        raise ArgumentError, "Conversation unavailable" unless chat.respondable? && chat.manual_responses? && chat.agents.exists?(agent.id)
        requested_at ||= message_dispatch&.accepted_at || Time.current
        raise Chat::ParticipantChanged, "Resident's conversation seat has changed" unless chat.agent_seated_for_request?(agent.id, requested_at)
        agent.reload.require_conversation_runtime!
        chat.agent_runtime_interactions.where(agent: agent, finished_at: nil).each(&:reconcile_activity!)
        raise Chat::AlreadyResponding, "#{agent.name} is already responding" if chat.agent_response_active?(agent)

        agent.with_lock(PendingWake::DECISION_LOCK) do
          raise Agent::RuntimeAvailability::Unavailable, "Resident backup is pending" if Backup::VmResident.held?(agent)
          create!(
            agent: agent, chat: chat, trigger_kind: "conversation",
            conversation_obfuscated_id: chat.to_param, requested_by: "souls.house",
            session_id: "#{agent.uuid}-#{chat.id}", started_at: Time.current,
            run_id: SecureRandom.uuid, execution_state: "queued",
            execution_deadline_at: [ PREPARATION_WINDOW.from_now, deadline ].compact.min,
            message_dispatch: message_dispatch,
            narration_shared: agent.share_working_narration?,
            response_chain_agent_ids: response_chain_agent_ids,
            response_requested_at: requested_at,
            follow_through_of: follow_through_of,
            stalled_thread_sweep: stalled_thread_sweep,
            provider_retry_of: provider_retry_of,
            wake_source_kinds: wake_source_kinds,
            requested_by_user: requested_by_user,
            requested_by_agent: requested_by_agent,
            enqueue_dispatch: enqueue
          )
        end
      end
    end
  end

  def live_activity?
    # Telegram uses the same opaque identity for delivery, not the room's
    # activity/event protocol (which requires a conversation).
    run_id.present? && trigger_kind != "telegram"
  end

  # A run a human message asked for may start only while that request still
  # stands: not discarded, author still a member, live activity still on.
  # Checked here, under the dispatch lock, because anything can change while
  # the run is queued. Once a claim wins, the run may reach the runtime and
  # nothing here can recall it.
  #
  # A claim Postgres kills to break a deadlock rolled back whole and reached no
  # runtime, so it is made once more. Left to fail, the run ends there and the
  # request is lost.
  def claim_dispatch!
    deadlocks ||= 0
    claim_dispatch_once!
  rescue ActiveRecord::Deadlocked
    raise if (deadlocks += 1) > 1

    reload
    retry
  end

  def claim_dispatch_once!
    return claim_released_wake! if released_pending_wake
    return claim_handoff! if message_handoffs.exists?
    return claim_stalled_sweep! if stalled_thread_sweep_id
    return claim_provider_retry! if provider_retry_of_id
    return claim_first_conversation! if Agent.exists?(first_conversation_interaction_id: id)
    if (commitment = Commitment.find_by(wake_interaction_id: id))
      return claim_commitment!(commitment)
    end
    if (occurrence = RhythmTidy.for_interaction(self))
      return claim_rhythm_tidy!(occurrence)
    end
    return claim_dispatch_unchecked! unless message_dispatch

    message_dispatch.with_lock do
      next claim_dispatch_unchecked! if message_dispatch.deliverable!

      with_lock { finish_execution!("cancelled") if dispatch_claimed_at.nil? }
      false
    end
  end

  # A run released from a PendingWake starts only if the wake would still be
  # released now (PendingWake#claim_refusal_reason), checked under the wake's
  # lock. Lock order: wake, then this interaction.
  def claim_released_wake!
    wake = released_pending_wake
    wake.with_lock do
      reason = wake.claim_refusal_reason
      unless reason
        update!(wake_source_kinds: wake.standing_source_kinds) if dispatch_claimed_at.nil?
        next claim_dispatch_unchecked!
      end

      # A run already claimed (a duplicate delivery) is left alone.
      refused = with_lock do
        next false unless dispatch_claimed_at.nil? && !execution_state.in?(TERMINAL_STATES)

        finish_execution!("cancelled")
        true
      end
      wake.update!(dropped_at: Time.current, drop_reason: "claim_refused:#{reason}") if refused
      false
    end
  end

  # A run a due commitment woke (Commitment#wake!) starts only while the
  # commitment could still be delivered: still activated, resident not
  # paused or held, still in the room (Commitment#claim_refusal_reason).
  # Checked under the commitment's lock, then this interaction's. Refused,
  # the commitment goes back to retrying with the reason; it is a scheduled
  # wake, never a person's deliberate override.
  def claim_commitment!(commitment)
    commitment.with_lock do
      reason = commitment.claim_refusal_reason
      next claim_dispatch_unchecked! unless reason

      refused = with_lock do
        next false unless dispatch_claimed_at.nil? && !execution_state.in?(TERMINAL_STATES)

        finish_execution!("cancelled")
        true
      end
      if refused && commitment.activated? && commitment.wake_interaction_id == id
        commitment.update!(wake_state: "retrying", wake_reason: "claim_refused:#{reason}")
      end
      false
    end
  end

  # A run a resident's handoff woke at once (MessageHandoff#dispatch!) starts
  # only while the request still stands, as a held one's release would:
  # message kept, author and recipient still in the room, recipient not
  # paused. Checked under the rows a withdrawal writes
  # (MessageHandoff#claim_refusal_reason), then this interaction.
  def claim_handoff!
    handoffs = message_handoffs.order(:id).to_a
    MessageHandoff.transaction do
      reasons = handoffs.map(&:claim_refusal_reason)
      next claim_dispatch_unchecked! if reasons.any?(&:nil?)

      refused = with_lock do
        next false unless dispatch_claimed_at.nil? && !execution_state.in?(TERMINAL_STATES)

        finish_execution!("cancelled")
        true
      end
      handoffs.zip(reasons).each { |handoff, reason| handoff.refuse_claim!(reason) } if refused
      false
    end
  end

  # A new resident's greeting (Agents::FirstConversation) starts only while it
  # is still owed to this run: nobody has written to the resident first, and
  # the resident is not paused, held or unready. The claim is made while the
  # chat row is locked, so a person's message (which touches that row) lands
  # either before the check and stops the greeting, or after the claim.
  # Lock order: chat, agent, then this interaction, as in reserve!.
  def claim_first_conversation!
    greeted = Agent.find_by(first_conversation_interaction_id: id)
    claimed = greeted && Agents::FirstConversation.new(greeted).claim(self) { claim_dispatch_unchecked! }
    return true if claimed

    with_lock { finish_execution!("cancelled") if dispatch_claimed_at.nil? && !execution_state.in?(TERMINAL_STATES) }
    false
  end

  # A rhythm tidy wake (RhythmTidyCheckJob) starts only while the run is
  # still nobody's: no person has spoken, nothing was tagged or flagged and
  # nothing else is running or owed a wake since it was reserved, and the
  # resident isn't paused or past its allowance brake (never essential), and
  # it is still within RhythmTidy::CACHE_WINDOW of the turn it continues. Otherwise it is cancelled, not deferred: the
  # question is asked once. Lock order: chat, agent, then this interaction.
  # The chat takes the full lock: a commitment being written here flags the
  # run, and only its foreign key says so until it commits.
  def claim_rhythm_tidy!(occurrence)
    chat.with_lock do
      agent.with_lock(PendingWake::DECISION_LOCK) do
        tidy = RhythmTidy.new(occurrence)
        refused = agent.paused? || tidy.refusal_reason(except: self) || tidy.past_cache_window? ||
          Agents::AllowanceBrake.interaction_reason(self)
        next claim_dispatch_unchecked! unless refused

        with_lock { finish_execution!("cancelled") if dispatch_claimed_at.nil? && !execution_state.in?(TERMINAL_STATES) }
        false
      end
    end
  end

  # A run the stalled-thread sweeper woke starts only while every gate that
  # allowed it still stands (StalledThreadWake.refusal_reason): waking and the
  # sweep switched on, the account opted in, the resident seated, available
  # and not paused. The agent row is locked for the check, so a pause either
  # lands first and stops the run, or lands after the claim. Lock order:
  # agent, then this interaction.
  def claim_stalled_sweep!
    agent.with_lock(PendingWake::DECISION_LOCK) do
      next claim_dispatch_unchecked! unless StalledThreadWake.refusal_reason(chat: chat, agent: agent)

      with_lock do
        next false unless dispatch_claimed_at.nil? && !execution_state.in?(TERMINAL_STATES)

        finish_execution!("cancelled")
      end
      false
    end
  end

  # A provider-edge retry (ProviderEdgeRetry) starts only while it would
  # still be reserved now: resident not paused, room open, nothing else of
  # the resident's here since the failure, caps not reached. Checked under
  # the room's lock, then the resident's, then this run's.
  def claim_provider_retry!
    chat.with_lock(PendingWake::DECISION_LOCK) do
      agent.with_lock(PendingWake::DECISION_LOCK) do
        next claim_dispatch_unchecked! unless ProviderEdgeRetry.new(provider_retry_of).refusal_reason(agent, woken: self)

        with_lock do
          next false unless dispatch_claimed_at.nil? && !execution_state.in?(TERMINAL_STATES)

          finish_execution!("cancelled")
        end
        false
      end
    end
  end

  def claim_dispatch_unchecked!
    with_lock do
      reconcile_activity!
      return false unless execution_state == "queued" && dispatch_claimed_at.nil?

      update!(dispatch_claimed_at: Time.current, execution_state: "preparing")
      true
    end
  end

  def activity_configuration!
    with_lock { prepare_activity_configuration! }
  end

  def prepare_activity_configuration!
    raise ArgumentError, "Runtime preparation expired" unless execution_state == "preparing" && execution_deadline_at&.future?

    token = SecureRandom.hex(32)
    # Resume and fresh fallback share one turn budget, with reporting grace.
    deadline = (agent.runtime_timeout_secs + 30).seconds.from_now
    update!(
      execution_deadline_at: deadline,
      activity_token_digest: Digest::SHA256.hexdigest(token),
      activity_token_expires_at: deadline + RELEASE_GRACE
    )
    {
      run_id: run_id,
      path: "/api/v1/runtime_runs/#{run_id}/events",
      token: token,
      deadline: deadline.iso8601,
      share_narration: narration_shared && agent.share_working_narration?
    }
  end

  def valid_activity_token?(token)
    token.is_a?(String) && token.bytesize <= 256 && activity_token_digest.present? &&
      activity_token_expires_at&.future? && chat&.respondable? &&
      chat.agents.exists?(agent_id) && agent.reload.eligible_for_conversation? &&
      ActiveSupport::SecurityUtils.secure_compare(activity_token_digest, Digest::SHA256.hexdigest(token))
  end

  def reconcile_activity!
    return if resident_turn.present? && !resident_turn.finished_at?
    return unless live_activity? && !execution_state.in?(TERMINAL_STATES) && execution_deadline_at&.past?

    with_lock do
      return unless live_activity? && !execution_state.in?(TERMINAL_STATES)

      latest_report = agent_runtime_attempts.maximum(:last_report_at)
      if dispatch_claimed_at.nil? && execution_deadline_at&.past?
        update!(execution_state: "cancelled", finished_at: Time.current)
      elsif execution_deadline_at&.past? && (latest_report || execution_deadline_at) < RELEASE_GRACE.ago
        update!(execution_state: "outcome_unknown", finished_at: Time.current)
      end
    end
  end

  def finish_execution!(state)
    return unless state.in?(TERMINAL_STATES)
    return if execution_state.in?(TERMINAL_STATES - [ "outcome_unknown" ])

    update!(execution_state: state, finished_at: Time.current, duration_ms: elapsed_ms)
  end

  # events: true sends the run's stored event history; :ongoing sends it only
  # while the run is still going. A finished run's history is only read when
  # someone expands its card, and it was most of a conversation page's weight
  # (194 of 224 KB on jMAQOj), so the page marks it events_deferred instead
  # and the card fetches it on expand.
  def live_activity_json(events: true)
    attempts = agent_runtime_attempts.loaded? ? agent_runtime_attempts.sort_by(&:number) : agent_runtime_attempts.order(:number).to_a
    latest = attempts.last
    stored_snapshot = latest&.snapshot || {}
    snapshot = stored_snapshot.slice("operations", "commentary", "plan", "plan_title", "plan_status", "narration_capability", "fallback", "phase")
    replies = linked_messages.count
    state = execution_state
    ongoing = !state.in?(TERMINAL_STATES)
    turn_ended_at = begin
      Time.iso8601(stored_snapshot[TURN_ENDED_KEY].to_s)
    rescue ArgumentError
      nil
    end
    exit_unconfirmed = ongoing && turn_ended_at.present? && turn_ended_at < EXIT_UNCONFIRMED_AFTER.ago
    health = if latest&.last_report_at
      latest.last_report_at < REPORT_FRESHNESS.ago && ongoing ? "stale" : "live"
    else
      "connecting"
    end
    waking = state.in?(%w[preparing running]) && health == "live" && !stored_snapshot["fallback"] && stored_snapshot["phase"] == "waking"
    snapshot.delete("phase") unless waking
    helpers_shared = narration_shared && agent.reload.share_working_narration?
    helpers = RuntimeSubagents.new(helpers_shared ? stored_snapshot[RuntimeSubagents::KEY] : nil)
    helpers.gap! if !ongoing || health != "live" || stored_snapshot["fallback"]
    snapshot.merge!(helpers.public_snapshot)
    out_of_memory = !ongoing && ran_out_of_memory?
    status_label = if waking
      "is waking up"
    elsif exit_unconfirmed
      "ended its turn; exit not confirmed"
    else
      {
        "queued" => "is queued", "preparing" => "is preparing",
        "running" => "is working", "completed" => "finished",
        "failed" => "finished with an error", "timed_out" => "timed out",
        "cancelled" => "was cancelled", "busy" => "is already busy",
        "outcome_unknown" => "lost contact; outcome unconfirmed"
      }[state].then { |label| out_of_memory ? "ran out of memory" : label }
    end
    include_events = events == true || (events == :ongoing && ongoing)
    stage = AgentRuntimeInteraction::StatusPresence.stage_for(
      state: state, waking: waking, health: health, exit_unconfirmed: exit_unconfirmed,
      out_of_memory: out_of_memory, fallback: stored_snapshot["fallback"].present?
    )
    {
      run_id: run_id, revision: attempts.sum(&:revision) + (ongoing ? 0 : 1_000_000),
      status: state, active: ongoing,
      status_label: status_label,
      **AgentRuntimeInteraction::StatusPresence.presentation(run_id: run_id, stage: stage, replied: replies.positive?),
      exit_unconfirmed: exit_unconfirmed,
      turn_ended_at: (turn_ended_at&.iso8601 if ongoing),
      reporter_health: health, snapshot: snapshot,
      narration_shared: helpers_shared,
      server_time: Time.current.iso8601(3),
      last_resident_post_at: (last_resident_post_at&.iso8601(3) if ongoing),
      last_report_at: latest&.last_report_at&.iso8601,
      reply_count: replies, reply_label: replies.positive? ? "#{replies} #{'reply'.pluralize(replies)} posted" : "No linked reply",
      detail_dropped: attempts.sum(&:dropped_count),
      history_truncated: [ attempts.sum(&:detail_count) - 100, 0 ].max
    }.merge(include_events ? { events: activity_events(attempts, helpers_shared) } : { events_deferred: true })
  end

  def activity_events(attempts, helpers_shared)
    attempts.flat_map { |attempt|
      attempt.agent_runtime_events.order(seq: :desc).limit(100).to_a.reverse.filter_map { |event|
        data = event.data.except(RuntimeSubagents::KEY, "subagents", "subagents_overflow", "subagents_overflow_capped")
        if event.event_type == "agent.status_changed"
          next unless helpers_shared
          data = RuntimeSubagents.public_child(event.data)
          next unless data
        end
        { id: "#{attempt.attempt_id}:#{event.seq}", type: event.event_type, data: data }
      }
    }.last(100)
  end

  private

  private :prepare_activity_configuration!, :claim_dispatch_once!, :claim_dispatch_unchecked!, :claim_released_wake!

  def enqueue_live_dispatch
    ManualAgentResponseJob.perform_later(chat, agent, runtime_interaction_id: id)
  end

end
