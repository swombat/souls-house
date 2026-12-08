class ResidentTurn < ApplicationRecord

  class SessionBusy < StandardError; end

  # The session is held by a turn the runtime cannot confirm stopped
  # (state unknown). Only an operator can clear it
  # (resolve_after_containment!), so this is not "busy": retrying gets the
  # same answer until someone acts, and a neutral answer hid Chris for 44
  # hours (#1263). ChaosTriggerClient answers it as a failure, not a 409.
  class SessionStuck < SessionBusy

    attr_reader :turn

    def initialize(turn)
      @turn = turn
      super("A previous turn's outcome is unknown; an operator must confirm it stopped")
    end

  end
  ACTIVE_STATES = %w[starting running unknown].freeze
  belongs_to :agent
  belongs_to :agent_runtime_interaction
  encrypts :payload
  scope :occupying_capacity, -> { where(state: ACTIVE_STATES) }
  scope :pending, -> { where(finished_at: nil) }

  def self.enabled?
    ENV["SOULSHOUSE_ASYNC_TURNS"] == "1"
  end

  def self.capacity
    Setting.instance.resident_turn_limit
  end

  def self.enqueue!(interaction, body, completion_context: {})
    transaction do
      connection.execute("SELECT pg_advisory_xact_lock(1936680308, 1)")
      raise SessionBusy, "Resident backup is pending" if Backup::VmResident.held?(interaction.agent)
      holders = pending.where(session_id: body.fetch(:session_id)).order(:id).to_a
      stuck = holders.find { |turn| turn.state == "unknown" }
      raise SessionStuck, stuck if stuck
      raise SessionBusy if holders.any?
      raise SessionBusy, "Resident is restarting with new credentials" if Agents::RemoteRuntime.refresh_pending?(interaction.agent)
      raise SessionBusy, "Resident is asleep: the payment for their plan has lapsed" if interaction.agent.billing_held?
      turn = create!(
        agent: interaction.agent, agent_runtime_interaction: interaction,
        dispatch_id: SecureRandom.uuid, session_id: body.fetch(:session_id),
        payload: body.to_json, completion_context: completion_context
      )
      interaction.update!(execution_state: "queued", execution_deadline_at: nil) if interaction.live_activity?
      ResidentTurnDispatchJob.perform_later
      turn
    end
  end

  # Single installation/host admission gate. No HTTP inside this transaction.
  # Starting and uncertain executions consume slots, even if callbacks say the
  # conversational output is finished. Only the runtime ledger proves exit.
  def self.admit!
    transaction do
      connection.execute("SELECT pg_advisory_xact_lock(1936680308, 1)")
      available = capacity - occupying_capacity.count
      return [] unless available.positive?

      busy_sessions = occupying_capacity.pluck(:session_id)
      last_admitted = where.not(admitted_at: nil).group(:agent_id).maximum(:admitted_at)
      selected = []
      candidates = where(state: "queued").order(:created_at, :id).to_a
      # Set under this gate; cleared without it, so a stale read only delays a
      # turn until the dispatch the roll enqueues when it clears the hold.
      rolling = Agent.where.not(runtime_roll_started_at: nil).pluck(:id).to_set
      # A VM rebooting onto a new kernel (KernelReboot): released when the
      # heartbeat shows the fresh boot, which dispatches again.
      rebooting = KernelReboot.holding_agent_ids
      # A resident being moved between servers (Agents::ServerMove): released
      # when the move settles, which dispatches again.
      moving = VmServerMove.holding_agent_ids
      while selected.length < available
        # A backup hold, a runtime roll (ops/deploy/roll-resident.rb) or a
        # kernel reboot keeps the turn queued: it waits for the hold to clear,
        # it isn't cancelled.
        eligible = candidates.reject do |turn|
          busy_sessions.include?(turn.session_id) || Backup::VmResident.held?(turn.agent) ||
            rolling.include?(turn.agent_id) || rebooting.include?(turn.agent_id) || moving.include?(turn.agent_id)
        end
        break if eligible.empty?
        turn = eligible.min_by { |item| [ last_admitted[item.agent_id] || Time.at(0), item.created_at, item.id ] }
        candidates.delete(turn)
        turn.lock!
        next unless turn.state == "queued" && !turn.finished_at?
        unless turn.eligible?
          turn.cancel!
          next
        end
        turn.update!(state: "starting", admitted_at: Time.current)
        selected << turn.id
        busy_sessions << turn.session_id
        last_admitted[turn.agent_id] = Time.current
      end
      selected
    end
  end

  # Site Admin's banner (#1263): every turn whose outcome is unknown, on
  # every Admin page, until an operator resolves it. Nil when there are none.
  def self.stuck_payload(limit: 10)
    stuck = pending.where(state: "unknown")
    count = stuck.count
    return if count.zero?

    {
      count: count,
      turns: stuck.includes(:agent).order(:admitted_at, :id).limit(limit).map { |turn|
        { id: turn.id, resident: turn.agent.name, since: (turn.unknown_since || turn.checked_at)&.iso8601,
          admitted_at: turn.admitted_at&.iso8601, diagnostic: turn.completion_context["dispatch_diagnostic"] }
      },
      path: "/admin/resident_turns"
    }
  end

  def cancel!
    with_lock do
      return if finished_at?
      update!(cancel_requested_at: Time.current)
      if state == "queued"
        agent_runtime_interaction.finish_execution!("cancelled")
        update!(state: "cancelled", finished_at: Time.current, payload: "{}")
      end
    end
    if finished_at?
      ResidentTurnCleanupJob.perform_later(agent_id) if Agents::Config.cold_start?
    else
      ResidentTurnPollJob.perform_later(id)
    end
  end

  def eligible?
    return false unless agent.active? && !agent.paused? && agent.external?
    return false if agent.billing_held?
    return false if agent.account.reload.disabled?
    return false unless Agents::RuntimeLocation.dispatchable?(agent)
    interaction = agent_runtime_interaction
    if interaction.chat
      return false unless interaction.chat.respondable? && interaction.chat.agents.exists?(agent_id)
    end
    return false unless dispatch_deliverable?
    subscription_id = completion_context["telegram_subscription_id"]
    return false if subscription_id && !TelegramSubscription.active.where(id: subscription_id, agent: agent).exists?
    visit_id = completion_context["visit_id"]
    return false if visit_id && !Visit.active.where(id: visit_id, agent: agent).exists?
    true
  end

  # A turn a human message or native invoke caused (#94 B) may only enter
  # the runtime while its dispatch still stands: not discarded, author still
  # a member, live activity on, inside the six-hour no-new-starts boundary.
  # The claim checked this, but a turn can wait a long time after it, so it
  # is checked again at admission and at the first runtime submission.
  # Settles the dispatch when it no longer stands. Lock order: turn, then
  # dispatch (admission holds the turn lock here); nothing takes a dispatch
  # lock and then a turn lock.
  # A new resident's queued greeting also stops standing once a person has
  # written to it first (Agents::FirstConversation.turn_deliverable?).
  def dispatch_deliverable?
    return false unless Agents::FirstConversation.turn_deliverable?(agent_runtime_interaction)
    if Agents::AllowanceBrake.interaction_reason(agent_runtime_interaction)
      update!(completion_context: completion_context.merge("allowance_brake_refused" => true))
      return false
    end

    dispatch = agent_runtime_interaction.message_dispatch
    dispatch.nil? || dispatch.with_lock { dispatch.deliverable! }
  end

  # The last pre-submission gate (#97 review): an admitted turn that has never
  # reached the runtime and whose dispatch no longer stands is withdrawn
  # through the normal cancellation path. The poll job then sends the runtime
  # a cancellation for that dispatch id instead of a submission, so the ledger
  # records it and capacity is released only by the runtime's answer, never
  # by this local decision.
  # An admitted turn not yet submitted is also withdrawn if its resident fell
  # asleep meanwhile (plan lapsed) or its account was disabled; a turn
  # already running is never touched here, it may finish within the drain.
  def withdraw_unless_deliverable!
    return if cancel_requested_at? ||
      (Agents::RuntimeLocation.dispatchable?(agent) && !agent.billing_held? &&
        !agent.account.reload.disabled? && dispatch_deliverable?)

    with_lock { update!(cancel_requested_at: Time.current) unless cancel_requested_at? || finished_at? }
  end

  def prepare!
    with_lock do
      return if prepared_at?
      interaction = agent_runtime_interaction
      body = JSON.parse(payload)
      if interaction.live_activity?
        interaction.update!(execution_state: "preparing", execution_deadline_at: 10.minutes.from_now)
        body["activity"] = interaction.activity_configuration!
      end
      update!(payload: body.to_json, prepared_at: Time.current)
    end
  end

  # How long a queued stuck-turn alert may go unfinished before the poll
  # queues it again, and how many times it will (#1263, Mira's review).
  UNKNOWN_ALERT_RETRY_AFTER = 30.minutes
  UNKNOWN_ALERT_MAX_ATTEMPTS = 6

  def record_check!(state: nil, diagnostic: nil)
    queue_alert = false
    with_lock do
      return if finished_at?
      context = completion_context.merge("dispatch_diagnostic" => diagnostic)
      fields = { checked_at: Time.current }
      fields[:state] = state if state
      # The alert is owed from the first time the turn is recorded unknown
      # (unknown_since, the once-per-lock latch: the poll records "unknown"
      # again every pass). Owed is durable: unknown_alert_pending stays set
      # until the job has told every site admin, so a job that was never
      # created (a worker exit after this commit, a failed queue write) or
      # that failed a send is queued again by a later poll, at most every
      # UNKNOWN_ALERT_RETRY_AFTER and UNKNOWN_ALERT_MAX_ATTEMPTS times.
      if (state || self.state) == "unknown"
        if context["unknown_since"].blank?
          context = context.merge("unknown_since" => Time.current.iso8601(6), "unknown_alert_pending" => true)
        end
        queue_alert = unknown_alert_due?(context)
      end
      update!(fields.merge(completion_context: context))
    end
    return unless queue_alert

    StuckResidentTurnAlertJob.perform_later(id)
    # Counted only once the job exists, so an enqueue that failed is tried
    # again on the next poll, not 30 minutes later (Reed).
    with_lock do
      update!(completion_context: completion_context.merge("unknown_alert_queued_at" => Time.current.iso8601(6),
        "unknown_alert_attempts" => completion_context["unknown_alert_attempts"].to_i + 1))
    end
  end

  def unknown_since
    Time.iso8601(completion_context["unknown_since"]) if completion_context["unknown_since"].present?
  rescue ArgumentError
    nil
  end

  # Console-only recovery until the operator has proved the previous process
  # group/container stopped. Never call from timeout or heartbeat automation.
  # Not atomic: the resident's own ledger first, then the house's (#1056). A
  # VM resident's turn is resolved through its runner; any failure there
  # raises before the house side is touched. If the VM committed but its
  # answer was lost, the house turn stays unknown and the normal poll
  # (ResidentTurnPollJob) reconciles it. Never use finish! for containment: it closes
  # only the house's side and leaves the VM's session reserved.
  def resolve_after_containment!(operator:, reason:, client: nil)
    raise ArgumentError, "site administrator and containment reason required" unless operator&.is_site_admin? && reason.to_s.strip.length >= 10
    raise ArgumentError, "only uncertain turns can be resolved" unless state == "unknown"
    client ||= trigger_client
    response = client.turn_status(dispatch_id)
    remote = response[:body]
    if response[:status] == 200 && remote["state"] == "unknown"
      response = client.resolve_turn(dispatch_id)
      raise "Runtime did not acknowledge containment" unless response.dig(:body, "state") == "cancelled"
    elsif !(response[:status] == 404 && remote["ledger_id"].present? && remote["ledger_id"] != ledger_id)
      raise "Runtime still executing or unreachable; reservation retained"
    end
    update!(completion_context: completion_context.merge("containment_operator_id" => operator.id, "containment_reason" => reason))
    finish!({ "status" => 409, "body" => { "status" => "cancelled" } }, cancelled: true)
  end

  # The client that reaches this turn's own ledger: the runner relay for a
  # resident on a VM, the trigger server for one on the house host.
  def trigger_client
    endpoint = agent_runtime_interaction.endpoint_url
    if Agents::RemoteRuntime.remote_endpoint?(endpoint)
      Agents::RemoteRuntime.client_for(self)
    else
      ChaosTriggerClient.new(endpoint, agent.trigger_bearer_token)
    end
  end

  def finish!(result, cancelled: false)
    hop = nil
    with_lock do
      return if finished_at?
      interaction = agent_runtime_interaction
      # The subscription refused before anything ran and the owner's paid
      # fallback may take the turn (#690): this turn is retired as hopped and
      # the run stays open for its fallback dispatch (ResidentFallbackHopJob).
      unless cancelled
        hop = interaction.with_lock { ResidentFallback::Hop.open!(interaction: interaction, result: result, check_sources: false) }
      end
      if hop
        now = Time.current
        update!(state: "finished", finished_at: now, hopped_at: now, payload: "{}")
        next
      end
      body = result["body"].is_a?(Hash) ? result["body"].deep_dup : {}
      unless body["status"].in?(%w[ok error timeout already_running])
        body["status"] = "error"
        body["returncode"] = 1
      end
      fields = { status: result.fetch("status"), body: body }
      fields[:execution_outcome] = "cancelled" if cancelled
      interaction.with_lock do
        # Containment resolves occupancy, not the accounting already received
        # before a shim crash. A synthetic cancellation has no replacement usage.
        unless cancelled && interaction.finished_at? && result.dig("body", "status") == "cancelled"
          interaction.update!(error_class: nil, error_message: nil)
          interaction.record_result!(fields)
        end
      end
      ResidentTurnCompletion.new(self, result.merge("body" => body)).call
      update!(state: cancelled ? "cancelled" : "finished", finished_at: Time.current, payload: "{}")
    end
    ResidentFallbackHopJob.perform_later(hop.id) if hop
    ResidentTurnDispatchJob.perform_later
    ResidentTurnCleanupJob.perform_later(agent_id) if Agents::Config.cold_start? && !hop
  end


  private

  def unknown_alert_due?(context)
    return false unless context["unknown_alert_pending"]
    return false if context["unknown_alert_attempts"].to_i >= UNKNOWN_ALERT_MAX_ATTEMPTS

    queued_at = Time.iso8601(context["unknown_alert_queued_at"]) if context["unknown_alert_queued_at"].present?
    queued_at.nil? || queued_at <= UNKNOWN_ALERT_RETRY_AFTER.ago
  rescue ArgumentError
    true
  end

end
