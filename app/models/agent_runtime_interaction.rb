class AgentRuntimeInteraction < ApplicationRecord

  include LiveActivity
  include ResponseChain
  include FailureReport

  SUPPORTED_TELEMETRY_SCHEMA_VERSION = 1
  LOCAL_USAGE_SCOPES = %w[invocation trigger].freeze
  RUNTIME_OUTPUT_CAPTURE_LIMIT = 4_000
  ACTIVE_WINDOW = 12.minutes
  QUIET_REASON_LIMIT = 500
  COST_ACTIVITY_FIELDS = %w[
    finished_at telemetry_schema_version usage_scope input_tokens uncached_input_tokens
    cache_creation_input_tokens cache_read_input_tokens cached_input_tokens
    output_tokens reasoning_output_tokens provider_request_count usage_complete
  ].freeze

  belongs_to :agent
  belongs_to :chat, optional: true
  has_many :linked_telegram_messages, class_name: "TelegramMessage", dependent: :nullify
  has_one :visit_wake, dependent: :nullify
  # The live one. A run whose subscription refused before it started and
  # which hopped to the paid fallback (#690) also keeps the retired turn.
  has_one :resident_turn, -> { where(hopped_at: nil) }, dependent: :destroy
  has_many :hopped_resident_turns, -> { where.not(hopped_at: nil) }, class_name: "ResidentTurn", dependent: :destroy
  # A follow-through nudge points at the run it continues (FollowThroughCheck).
  belongs_to :follow_through_of, class_name: "AgentRuntimeInteraction", optional: true
  belongs_to :stalled_thread_sweep, optional: true
  # The failed run a provider-edge retry or recovery wake continues
  # (ProviderEdgeRetry); unique, so one failed run gets at most one.
  belongs_to :provider_retry_of, class_name: "AgentRuntimeInteraction", optional: true
  has_one :provider_retry, class_name: "AgentRuntimeInteraction", foreign_key: :provider_retry_of_id,
    inverse_of: :provider_retry_of, dependent: :nullify
  # The person whose button press reserved this run (BusyRunRetryJob).
  belongs_to :requested_by_user, class_name: "User", optional: true
  belongs_to :requested_by_agent, class_name: "Agent", optional: true
  has_one :follow_through_nudge, class_name: "AgentRuntimeInteraction", foreign_key: :follow_through_of_id,
    inverse_of: :follow_through_of, dependent: :nullify
  after_commit :broadcast_agent_runtime_interactions_refresh, on: [ :create, :update, :destroy ]
  # The resident cards' session spinners (ResidentSessions): a run starting or
  # ending, not its telemetry.
  # (One callback: Rails keeps only the last after_commit for a method name.)
  after_commit :refresh_resident_sessions, if: -> {
    previously_new_record? || destroyed? || saved_change_to_finished_at? || saved_change_to_execution_state?
  }
  after_save :broadcast_rhythm_activity_after_commit, if: -> {
    saved_changes.keys.intersect?(%w[id execution_state agent_id message_dispatch_id])
  }
  after_destroy :broadcast_rhythm_activity_after_commit
  after_save :refresh_account_cost_activity, if: -> {
    saved_changes.keys.intersect?(COST_ACTIVITY_FIELDS)
  }
  after_update_commit :enqueue_follow_through_check, if: -> { saved_change_to_finished_at? && finished_at.present? }
  after_update_commit :enqueue_pending_wake_release, if: -> { saved_change_to_finished_at? && finished_at.present? && trigger_kind.in?([ "conversation", QuietWake::TRIGGER_KIND ]) }
  after_update_commit :enqueue_oom_check, if: -> { saved_change_to_finished_at? && finished_at.present? }
  after_update_commit :enqueue_rhythm_tidy_check, if: -> { saved_change_to_finished_at? && finished_at.present? && trigger_kind == "conversation" && chat_id }
  after_update_commit :enqueue_telegram_completion_notice, if: -> {
    trigger_kind == "telegram" && saved_change_to_finished_at? && finished_at.present? && runtime_status == "ok"
  }
  after_update_commit :enqueue_visit_wake_completion, if: -> {
    trigger_kind == "visit" && saved_change_to_finished_at? && finished_at.present?
  }
  # A handoff to this resident is delivered once a run reads it, and blocked
  # if the run meant to read it ends without doing so (MessageHandoff).
  after_update_commit :sync_message_handoffs, if: -> {
    chat_id && trigger_kind == "conversation" && (saved_change_to_finished_at? || saved_change_to_runtime_status?)
  }
  # A person's request that found the resident still letting go of its
  # previous run is asked again a moment later (BusyRunRetryJob).
  after_update_commit :enqueue_busy_run_retry, if: -> {
    saved_change_to_execution_state? && BusyRunRetryJob.retry?(self)
  }

  validates :trigger_kind, presence: true
  validates :started_at, presence: true
  validates :provider_auth_mode, inclusion: { in: Agent::PROVIDER_AUTH_MODES }

  def enqueue_telegram_completion_notice
    TelegramTurnCompletionNoticeJob.perform_later(id)
  rescue StandardError => error
    Rails.logger.warn("Telegram completion notice enqueue failed for interaction #{id}: #{error.class}")
  end

  def enqueue_visit_wake_completion
    Visits::CompleteWakeJob.perform_later(id)
  rescue StandardError => error
    Rails.logger.warn("Visit wake completion enqueue failed for interaction #{id}: #{error.class}")
  end
  private :enqueue_visit_wake_completion

  def enqueue_busy_run_retry
    BusyRunRetryJob.set(wait: BusyRunRetryJob::DELAY).perform_later(id)
  rescue StandardError => error
    Rails.logger.warn("Busy run retry enqueue failed for interaction #{id}: #{error.class}")
  end
  private :enqueue_telegram_completion_notice

  # Why a quiet-reason submission was refused; the message is for the resident.
  class QuietReasonRefused < StandardError; end

  # The resident's own account of why this run ends without a reply. It is
  # shown to everyone in the room under the run's activity card, labelled as
  # the resident's claim; it is never a message, wakes nobody, and is not read
  # by the stalled-thread sweeper. A later submission replaces an earlier one.
  def record_quiet_reason!(text)
    text = text.to_s.strip
    raise QuietReasonRefused, "reason is empty" if text.empty?
    raise QuietReasonRefused, "reason must be at most #{QUIET_REASON_LIMIT} characters" if text.length > QUIET_REASON_LIMIT
    raise QuietReasonRefused, "reason must not contain NUL" if text.include?("\0")

    with_lock do
      if linked_messages.exists?
        raise QuietReasonRefused, "this run has already posted a reply here; a quiet reason is only for a run that ends without one"
      end

      update!(quiet_reason: text, quiet_reason_at: Time.current)
    end
  end

  # The stated reason as the room sees it: only on a run that finished cleanly
  # without a linked reply. A reply posted after the reason hides it.
  def visible_quiet_reason
    return if quiet_reason.blank? || finished_at.blank?
    cleanly_finished = live_activity? ? execution_state == "completed" : chat_activity_status != "failed"
    return unless cleanly_finished
    return if linked_messages.exists?

    { text: quiet_reason, at: quiet_reason_at&.iso8601 }
  end

  def refresh_resident_sessions
    ResidentSessions.refresh_for(agent)
  end
  private :refresh_resident_sessions

  def refresh_account_cost_activity
    # Read the persisted home, not a stale association or a guest conversation.
    AccountCostActivity.refresh!(Agent.where(id: agent_id).pluck(:account_id))
  end
  private :refresh_account_cost_activity

  scope :recent, -> { order(created_at: :desc) }
  scope :timeline_order, -> { order(Arel.sql("COALESCE(finished_at, started_at, created_at) ASC"), :id) }
  scope :active, -> { where(finished_at: nil).where("run_id IS NOT NULL OR started_at >= ?", ACTIVE_WINDOW.ago) }
  # Shown as working: the sidebar's avatar rings and the room switchers' spinners.
  scope :working, -> {
    active.where("agent_runtime_interactions.execution_state IS NULL OR agent_runtime_interactions.execution_state NOT IN (?)", TERMINAL_STATES)
  }
  def self.waking_phase_sql(cutoff = REPORT_FRESHNESS.ago)
    sanitize_sql_array([ <<~SQL.squish, cutoff ])
      agent_runtime_interactions.execution_state IN ('preparing', 'running')
      AND COALESCE((
        SELECT ara.last_report_at >= ?
          AND ara.snapshot ->> 'phase' = 'waking'
          AND COALESCE((ara.snapshot ->> 'fallback')::boolean, false) = false
        FROM agent_runtime_attempts ara
        WHERE ara.agent_runtime_interaction_id = agent_runtime_interactions.id
        ORDER BY ara.number DESC
        LIMIT 1
      ), false)
    SQL
  end
  scope :waking, -> { working.where(Arel.sql(waking_phase_sql)) }

  def self.record_trigger!(agent:, chat:, trigger_kind:, conversation_id:, requested_by:, session_id:, endpoint_url:, request_text:, last_included_message_id: nil, shown_message_ids: [], provider_auth_mode: "api_key", provider: nil, model: nil, wake_source_kinds: [], requested_at: nil, admission: nil)
    interaction = transaction do
      # A turn the house starts on its own (the quiet wake) brings its own
      # admission: it takes the room and resident locks, room first, and
      # raises if what it was reserved for changed while the runtime was
      # being readied.
      admission&.call
      # Legacy conversation transport still admits under the same room lock as
      # live reservations and seat removal; never hold it across the network.
      admit_conversation_turn!(agent, chat, requested_at) if trigger_kind == "conversation" && requested_at
      agent.with_lock(PendingWake::DECISION_LOCK) do
        raise Agent::RuntimeAvailability::Unavailable, "Resident is inactive" unless agent.active?
        if Agents::RemoteRuntime.refresh_pending?(agent)
          raise Agent::RuntimeAvailability::Unavailable, "Resident is restarting with new credentials"
        end
        raise Agent::RuntimeAvailability::HeldForBackup.new(agent) if Backup::VmResident.held?(agent)
        create!(
          agent: agent,
          chat: chat,
          trigger_kind: trigger_kind,
          conversation_obfuscated_id: conversation_id,
          requested_by: requested_by,
          wake_source_kinds: wake_source_kinds,
          session_id: session_id,
          endpoint_url: endpoint_url,
          request_text: request_text,
          last_included_message_id: last_included_message_id,
          shown_message_ids: shown_message_ids,
          run_id: (SecureRandom.uuid if trigger_kind == "telegram"),
          provider_auth_mode: provider_auth_mode,
          provider: provider,
          model: model,
          started_at: Time.current
        )
      end
    end

    result = yield interaction
    interaction.record_result!(result)
    result
  rescue StandardError => e
    interaction&.record_error!(e)
    raise
  end

  def self.admit_conversation_turn!(agent, chat, requested_at)
    chat.lock!(PendingWake::DECISION_LOCK)
    raise ArgumentError, "Conversation unavailable" unless chat.respondable? && chat.manual_responses?
    raise Chat::ParticipantChanged, "Resident's conversation seat has changed" unless chat.agent_seated_for_request?(agent.id, requested_at)
    raise Chat::AlreadyResponding, "#{agent.name} is already responding" if chat.agent_response_active?(agent)
  end
  private_class_method :admit_conversation_turn!

  def record_result!(result = nil, from_callback: false, **fields)
    result ||= fields
    if result[:status] == 202 && result.dig(:body, "status") == "queued"
      update!(transport_status: 202)
      return
    end
    return if from_callback && transport_status.present? && runtime_status.in?(%w[ok error timeout already_running])
    body = (result[:body] || {}).deep_dup
    if live_activity? && !from_callback && !body["status"].in?(%w[ok error timeout already_running])
      # A proxy error (or malformed response) cannot establish process exit.
      update!(transport_status: result[:status], response_body: body)
      return
    end
    full_invocation_text = body.delete("full_invocation_text")
    if trigger_kind == "wake"
      full_invocation_text = HeartbeatNoteText.redact(full_invocation_text)
      %w[stdout stderr].each { |key| body[key] = HeartbeatNoteText.redact(body[key]) }
    end
    # `self.`: a bare local here would shadow the attribute as nil.
    kept_stdout = trigger_kind == "wake" ? HeartbeatNoteText.redact(self.stdout) : self.stdout
    kept_stderr = trigger_kind == "wake" ? HeartbeatNoteText.redact(self.stderr) : self.stderr
    telemetry = body["telemetry"].presence || {}
    runtime = telemetry["runtime"].presence || {}
    session = telemetry["session"].presence || {}
    prompt = telemetry["prompt"].presence || {}
    telemetry_usage = telemetry["usage"]
    versioned_usage = telemetry_usage.is_a?(Hash)
    usage = versioned_usage ? telemetry_usage : body["usage"].presence || {}
    # Only the versioned telemetry envelope promises invocation-local usage.
    # Unversioned fields may still be process-cumulative output from an older
    # Chaos runtime, so keep them in the compatibility columns rather than
    # presenting them as trustworthy detailed accounting.
    detailed_usage = versioned_usage
    cache_read_tokens = cache_read_tokens_from(usage) if detailed_usage
    compatible_cached_tokens = detailed_usage ? cache_read_tokens : usage["cached_input_tokens"]
    cache_creation_tokens = usage["cache_creation_input_tokens"] if detailed_usage
    uncached_tokens = uncached_input_tokens_from(
      usage,
      cache_creation_tokens: cache_creation_tokens,
      cache_read_tokens: cache_read_tokens
    ) if detailed_usage
    reasoning_output_tokens = usage["reasoning_output_tokens"] if detailed_usage
    provider_request_count = usage["provider_request_count"] if detailed_usage

    update!(
      transport_status: from_callback ? transport_status : result[:status],
      runtime_status: body["status"],
      runtime_returncode: body["returncode"],
      stdout: from_callback ? kept_stdout : body["stdout"],
      stderr: from_callback ? kept_stderr : body["stderr"],
      full_invocation_text: full_invocation_text,
      chaos_session_id: session["chaos_process_id"] || body["chaos_session_id"],
      session_resumed: body.key?("session_resumed") ? body["session_resumed"] : derived_session_flag(session, "resumed"),
      fresh_fallback: body.key?("fresh_fallback") ? body["fresh_fallback"] : derived_session_flag(session, "fresh_fallback"),
      telemetry_schema_version: telemetry["schema_version"],
      chaos_telemetry_status: telemetry["chaos_telemetry_status"],
      unsupported_chaos_telemetry_schema_version: telemetry["unsupported_chaos_telemetry_schema_version"],
      chaos_version: runtime["chaos_version"],
      provider: runtime["provider"] || provider,
      model: runtime["model"] || model,
      cache_ttl: runtime["cache_ttl"],
      persistent_session_requested: session["persistent_requested"],
      session_mapping_found: session["mapping_found"],
      resume_attempted: session["resume_attempted"],
      session_outcome: session["outcome"],
      session_roll_reason: session["roll_reason"] || body["session_roll_reason"],
      changed_identity_files: session.key?("changed_identity_files") ? session["changed_identity_files"] : changed_identity_files,
      prior_chaos_session_id: session["prior_chaos_process_id"],
      session_trigger_sequence: session["trigger_sequence"],
      session_age_seconds: session["session_age_seconds"],
      prompt_mode: prompt["mode"],
      full_prompt_bytes: prompt["full_prompt_bytes"],
      delta_prompt_bytes: prompt["delta_prompt_bytes"],
      selected_prompt_bytes: prompt["selected_prompt_bytes"],
      prompt_component_bytes: prompt.key?("components") ? prompt["components"] : prompt_component_bytes,
      usage_scope: usage["scope"],
      input_tokens: usage["input_tokens"],
      uncached_input_tokens: uncached_tokens,
      cache_creation_input_tokens: cache_creation_tokens,
      cache_read_input_tokens: cache_read_tokens,
      cached_input_tokens: compatible_cached_tokens,
      output_tokens: usage["output_tokens"],
      reasoning_output_tokens: reasoning_output_tokens,
      provider_request_count: provider_request_count,
      usage_complete: usage_complete_value(versioned_usage, usage),
      response_body: body,
      finished_at: Time.current,
      duration_ms: elapsed_ms
    )
    record_hook_presence
    if live_activity?
      state = if result[:execution_outcome]
        result[:execution_outcome]
      elsif result[:status] == 409 && body["status"] == "already_running"
        "busy"
      elsif body["status"] == "timeout"
        "timed_out"
      elsif body["returncode"].to_i.nonzero? || result[:status].to_i >= 400
        "failed"
      else
        "completed"
      end
      finish_execution!(state)
    end
  end

  # jaMBVj: never let the hook check stand between a run and its result.
  def record_hook_presence
    HookPresence.evaluate!(self)
  rescue StandardError => error
    Rails.logger.warn("hook presence check failed for interaction #{id}: #{error.class}: #{error.message}")
    nil
  end

  def record_error!(error)
    if ResidentTurn.pending.exists?(agent_runtime_interaction_id: id)
      update!(error_class: error.class.name, error_message: error.message)
      return
    end
    if live_activity?
      with_lock do
        update!(error_class: error.class.name, error_message: error.message)
        # Connect failures precede any request bytes; read/reset failures don't.
        # A VM resident that can't take a turn is refused before dispatch (#868).
        before_send = activity_token_digest.nil? || error.is_a?(Agents::RemoteRuntime::Unavailable) || [
          "Errno::ECONNREFUSED", "Errno::EHOSTUNREACH", "Errno::ENETUNREACH", "SocketError", "Net::OpenTimeout"
        ].include?(error.class.name)
        if before_send
          update!(execution_deadline_at: Time.current, activity_token_expires_at: Time.current)
          finish_execution!("failed")
        end
      end
      return
    end
    update!(
      error_class: error.class.name,
      error_message: error.message,
      finished_at: Time.current,
      duration_ms: elapsed_ms
    )
  end

  # When this run's resident last posted something visible in this run's
  # conversation. The runtime's silence clock reads it from the activity ack:
  # what the people in the room have actually seen, not tool activity or stdout.
  # Another resident's reply, a discarded or still-streaming row, a progress row,
  # an empty placeholder and unreclaimed safeguard-labelled house speech don't
  # count. A genuine attachment-only post and reclaimed speech do. This is the
  # one definition: the activity ack and the activity card both read it.
  def last_resident_post_at
    return unless chat_id

    posts = Message.kept.where(chat_id:, agent_id:, role: "assistant", progress_message: false, streaming: false)
      .without_safeguard_label
      .where(created_at: created_at..)
    with_attachments = ActiveStorage::Attachment.where(record_type: "Message", name: "attachments").select(:record_id)
    posts.where("messages.content ~ '[^[:space:]]'")
      .or(posts.where(id: with_attachments))
      .maximum(:created_at)
  end

  MID_RUN_MESSAGE_LIMIT = 10
  MID_RUN_MESSAGE_CHARS = 1_500

  # What has been posted in this run's conversation since the transcript this
  # run was shown, so the runtime can put it into the running turn. It reads
  # past `last_included_message_id` and never moves it: the transcript cursor
  # still advances only when a run's transcript is built, so a message seen
  # here mid-run is in the next run's transcript as well. Kept, finished rows
  # only; not this resident's own posts, not progress rows, not
  # safeguard-labelled speech (the next transcript labels that properly),
  # not empty placeholders. The newest few, oldest first, each text bounded.
  def messages_since_transcript
    return [] unless chat_id && last_included_message_id && trigger_kind == "conversation" && finished_at.nil?

    scope = Message.kept.where(chat_id:, progress_message: false, streaming: false)
      .where("messages.id > ?", last_included_message_id)
      .where("messages.agent_id IS DISTINCT FROM ?", agent_id)
      .without_safeguard_label
    with_attachments = ActiveStorage::Attachment.where(record_type: "Message", name: "attachments").select(:record_id)
    messages = scope.where("messages.content ~ '[^[:space:]]'").or(scope.where(id: with_attachments))
      .includes(:user, :agent, attachments_attachments: :blob)
      .order(id: :desc).limit(MID_RUN_MESSAGE_LIMIT).to_a.reverse
    labels = messages.any?(&:user) ? ResidentFacingName.labels_for_chat(chat) : {}
    messages.map { |message| mid_run_message_json(message, labels:) }
  end

  def ran_out_of_memory?
    container_oom_kills.to_i.positive? && finished_at.present? && ended_badly?
  end

  def out_of_memory_message
    return unless ran_out_of_memory?

    "Ran out of memory: the kernel killed #{container_oom_kills} #{'process'.pluralize(container_oom_kills)} " \
      "in this resident's container (limit #{agent&.container_memory_mb} MB) during the run."
  end

  OOM_CHECKED_STATES = %w[failed timed_out outcome_unknown].freeze

  # Failed, timed out or lost; for a run without live activity, any failure.
  def ended_badly?
    execution_state.present? ? execution_state.in?(OOM_CHECKED_STATES) : chat_activity_status == "failed"
  end

  def cache_read_ratio
    token_ratio(cache_read_input_tokens)
  end

  def cache_creation_ratio
    token_ratio(cache_creation_input_tokens)
  end

  def fresh_session?
    session_outcome.in?(%w[legacy_fresh fresh])
  end

  def resumed_session?
    session_outcome == "resumed"
  end

  def cold_start?
    prompt_mode == "full" || fresh_session? || session_outcome.in?(%w[rolled fresh_fallback])
  end

  def provider_requests_per_trigger
    provider_request_count
  end

  def local_usage?
    telemetry_schema_version == SUPPORTED_TELEMETRY_SCHEMA_VERSION &&
      usage_scope.in?(LOCAL_USAGE_SCOPES)
  end

  def telemetry_state
    return "unavailable" if telemetry_schema_version.nil?
    return "unsupported" if telemetry_schema_version > SUPPORTED_TELEMETRY_SCHEMA_VERSION ||
      chaos_telemetry_status == "unsupported" ||
      unsupported_chaos_telemetry_schema_version.present?
    return "unavailable" if chaos_telemetry_status.in?(%w[missing legacy])
    return "complete" if usage_complete == true && local_usage?

    "incomplete"
  end

  def token_breakdown
    {
      input: input_tokens,
      uncached_input: uncached_input_tokens,
      cache_creation_input: cache_creation_input_tokens,
      cache_read_input: cache_read_input_tokens,
      output: output_tokens,
      reasoning_output: reasoning_output_tokens
    }
  end

  def estimated_cost
    AgentRuntimeInteractionCost.new(self).call.merge(
      provider_auth_mode: provider_auth_mode,
      applies_to_billing: !subscription_based?
    )
  end

  def subscription_based?
    provider_auth_mode == "oauth_account" || provider == "kimi"
  end

  def as_debug_json
    {
      id: id,
      trigger_kind: trigger_kind,
      session_id: session_id,
      conversation_id: conversation_obfuscated_id,
      requested_by: requested_by,
      endpoint_url: endpoint_url,
      transport_status: transport_status,
      runtime_status: runtime_status,
      runtime_returncode: runtime_returncode,
      stdout: stdout,
      stderr: stderr,
      error_class: error_class,
      error_message: error_message,
      setup_refusal: setup_refusal,
      failure_reason: failure_reason,
      container_oom_kills: container_oom_kills,
      out_of_memory_message: out_of_memory_message,
      chaos_session_id: chaos_session_id,
      session_resumed: session_resumed,
      fresh_fallback: fresh_fallback,
      telemetry_schema_version: telemetry_schema_version,
      chaos_telemetry_status: chaos_telemetry_status,
      unsupported_chaos_telemetry_schema_version: unsupported_chaos_telemetry_schema_version,
      chaos_version: chaos_version,
      provider: provider,
      model: model,
      provider_auth_mode: provider_auth_mode,
      subscription_based: subscription_based?,
      cache_ttl: cache_ttl,
      persistent_session_requested: persistent_session_requested,
      session_mapping_found: session_mapping_found,
      resume_attempted: resume_attempted,
      session_outcome: session_outcome,
      session_roll_reason: session_roll_reason,
      changed_identity_files: changed_identity_files,
      prior_chaos_session_id: prior_chaos_session_id,
      session_trigger_sequence: session_trigger_sequence,
      session_age_seconds: session_age_seconds,
      prompt_mode: prompt_mode,
      full_prompt_bytes: full_prompt_bytes,
      delta_prompt_bytes: delta_prompt_bytes,
      selected_prompt_bytes: selected_prompt_bytes,
      prompt_component_bytes: prompt_component_bytes,
      usage_scope: usage_scope,
      input_tokens: input_tokens,
      uncached_input_tokens: uncached_input_tokens,
      cache_creation_input_tokens: cache_creation_input_tokens,
      cache_read_input_tokens: cache_read_input_tokens,
      cached_input_tokens: cached_input_tokens,
      output_tokens: output_tokens,
      reasoning_output_tokens: reasoning_output_tokens,
      provider_request_count: provider_request_count,
      usage_complete: usage_complete,
      estimated_cost: estimated_cost,
      started_at: started_at&.iso8601,
      finished_at: finished_at&.iso8601,
      duration_ms: duration_ms,
      created_at: created_at&.iso8601
    }
  end

  # The catalogue label for a runtime model id ("claude-fable-5-1"), which
  # is what the shim reports, or the id itself when the catalogue lacks it.
  def self.model_label_for(model)
    return if model.blank?

    entry = Chat::MODELS.find { |m| m[:provider_model_id] == model || m[:model_id] == model }
    entry ? entry[:label] : model
  end

  def as_chat_activity_json(events: true)
    safe = {
      id: to_param,
      agent_id: agent.to_param,
      agent_name: agent.name,
      agent_icon: agent.icon,
      agent_colour: agent.colour,
      agent_avatar_url: agent.avatar_url,
      trigger_kind: trigger_kind,
      status: chat_activity_status,
      status_label: chat_activity_status_label,
      active: active?,
      conversation_id: conversation_obfuscated_id,
      transport_status: transport_status,
      runtime_status: runtime_status,
      runtime_returncode: runtime_returncode,
      started_at: started_at&.iso8601,
      finished_at: finished_at&.iso8601,
      duration_ms: duration_ms,
      created_at: created_at&.iso8601,
      model: model,
      model_label: self.class.model_label_for(model),
      quiet_reason: visible_quiet_reason,
      hook_warning: hook_warning
    }
    live_activity? ? safe.merge(live_activity_json(events:)) : safe
  end

  def as_cost_json
    {
      id: to_param,
      # A private conversation's runs are listed on account-wide pages, so
      # they say only that much there (eKmnrJ): no title, link or summary.
      chat_id: private_chat? ? nil : chat&.to_param,
      chat_title: private_chat? ? "A private conversation" : chat&.title_or_default,
      trigger_kind: trigger_kind,
      summary: private_chat? ? nil : interaction_summary,
      requested_by: requested_by,
      provider: provider,
      model: model,
      provider_auth_mode: provider_auth_mode,
      subscription_based: subscription_based?,
      session_outcome: session_outcome,
      prompt_mode: prompt_mode,
      provider_request_count: local_usage? ? provider_request_count : nil,
      telemetry_state: telemetry_state,
      usage_complete: usage_complete,
      tokens: {
        uncached_input_tokens: local_usage? ? uncached_input_tokens : nil,
        cache_creation_input_tokens: local_usage? ? cache_creation_input_tokens : nil,
        cache_read_input_tokens: local_usage? ? cache_read_input_tokens : nil,
        output_tokens: local_usage? ? output_tokens : nil,
        reasoning_output_tokens: local_usage? ? reasoning_output_tokens : nil
      },
      estimated_cost: estimated_cost,
      started_at: started_at&.iso8601,
      duration_ms: duration_ms
    }
  end

  def private_chat? = chat&.private? || false

  def as_session_json
    as_cost_json.merge(
      session_id: session_id,
      conversation_id: private_chat? ? nil : conversation_obfuscated_id,
      transport_status: transport_status,
      runtime_status: runtime_status,
      runtime_returncode: runtime_returncode,
      stdout: private_chat? ? nil : stdout,
      stderr: private_chat? ? nil : stderr,
      stdout_chars: stdout.to_s.length,
      stderr_chars: stderr.to_s.length,
      output_capture_limit_chars: RUNTIME_OUTPUT_CAPTURE_LIMIT,
      stdout_may_be_truncated: stdout.to_s.length >= RUNTIME_OUTPUT_CAPTURE_LIMIT,
      stderr_may_be_truncated: stderr.to_s.length >= RUNTIME_OUTPUT_CAPTURE_LIMIT,
      error_class: error_class,
      error_message: error_message,
      setup_refusal: setup_refusal,
      failure_reason: failure_reason,
      container_oom_kills: container_oom_kills,
      out_of_memory_message: out_of_memory_message,
      chaos_session_id: chaos_session_id,
      prior_chaos_session_id: prior_chaos_session_id,
      session_roll_reason: session_roll_reason,
      session_trigger_sequence: session_trigger_sequence,
      session_age_seconds: session_age_seconds,
      persistent_session_requested: persistent_session_requested,
      session_mapping_found: session_mapping_found,
      resume_attempted: resume_attempted,
      full_prompt_bytes: full_prompt_bytes,
      delta_prompt_bytes: delta_prompt_bytes,
      selected_prompt_bytes: selected_prompt_bytes,
      prompt_component_bytes: prompt_component_bytes,
      chaos_version: chaos_version,
      cache_ttl: cache_ttl,
      finished_at: finished_at&.iso8601
    )
  end

  # The house's own sentence when it refused a scheduled run before dispatch
  # (Agents::InferenceAvailability.scheduled_refusal): what setup is missing.
  # Only that one field of the response body, never the body itself.
  # The safe cause line for a failed run (RunFailureNotice's wording), so
  # the Runs tab says why without opening the output. Nil unless it failed.
  def failure_reason
    category = failure_category
    return unless category

    cause = RunFailureNotice.cause_for(category, provider: provider)
    # Why, sanitised at the gateway (#725): the provider's refusal, or the
    # house's own check that refused it first. Only for this category; the
    # room notice keeps the category alone.
    if category == "house_provider_refused" && inference_refusal_reason.present?
      cause = "#{cause} (reason: #{inference_refusal_reason})"
    end
    # What the runtime itself said, redacted and bounded in the container
    # before it left (trigger_shim.py runtime_failure, #843). Runs tab and
    # Site Admin only; the room notice keeps the category alone.
    if category.in?([ "runtime_error", ProviderCreditRefusal::KIND, *FailureReport::PROVIDER_EDGE_CATEGORIES ]) && (said = runtime_failure_text)
      cause = "#{cause} (runtime said: #{said})"
    end
    # Which model, and the house's own sentence for why it refused (#1118).
    if category.in?(SELECTION_REFUSALS) && (detail = selection_refusal_text(category))
      cause = "#{cause} (#{detail})"
    end
    # The CLI's refusal as the runtime recorded it: the category is only
    # given when that text shows the refusal (ModelRefusal, #1118).
    if category == "model_unavailable" && (said = runtime_failure_text)
      cause = "#{cause} (runtime said: #{said})"
    end
    # A VM resident's own reason (#868), written by the house, not the runtime.
    if category == "runtime_unavailable" && error_class.in?(REMOTE_UNAVAILABLE_ERROR_CLASSES) && error_message.present?
      cause = "#{cause} (#{error_message.truncate(300)})"
    end
    cause
  end

  def selection_refusal_text(category)
    return unless response_body.is_a?(Hash)

    label = Agent.label_for_model(response_body["selected_model_id"]) if response_body["selected_model_id"].present?
    if category == "model_not_on_list"
      label
    elsif response_body["selection_problem"].present?
      [ label, response_body["selection_problem"] ].compact.join(" ").truncate(300)
    end
  end

  def runtime_failure_recorded?
    runtime_failure_text.present?
  end

  def runtime_failure_text
    failure = response_body["runtime_failure"] if response_body.is_a?(Hash)
    return unless failure.is_a?(Hash) && failure["message"].present?

    [ failure["code"].presence, failure["message"] ].compact.join(": ").truncate(700)
  end

  def setup_refusal
    return unless response_body.is_a?(Hash) && response_body["error_kind"] == Agents::InferenceAvailability::NEEDS_SETUP

    response_body["error"].to_s.presence
  end

  def visible_in_chat_timeline?
    true
  end

  def active?
    return !execution_state.in?(TERMINAL_STATES) if live_activity?

    finished_at.blank? && started_at.present? && started_at >= ACTIVE_WINDOW.ago
  end

  def session_busy?
    transport_status == 409 && runtime_status == "already_running"
  end

  private

  def broadcast_rhythm_activity_after_commit
    # The occurrence renders the dispatch's run list and execution states,
    # not token usage, transport results, leases or telemetry snapshots.
    dispatch_ids = [ message_dispatch_id ]
    dispatch_ids << message_dispatch_id_before_last_save if !destroyed? && saved_change_to_message_dispatch_id?
    dispatch_ids = dispatch_ids.compact.uniq
    return if dispatch_ids.empty?

    ActiveRecord.after_all_transactions_commit do
      accounts = MessageDispatch.where(id: dispatch_ids).filter_map(&:rhythm_activity_account)
      accounts.uniq(&:id).each { |account| RhythmActivity.broadcast_for(account) }
    end
  end

  def mid_run_message_json(message, labels: {})
    author = ExternalAgentResponseRequest.speaker_for(message, labels:)
    text = message.content.to_s.strip
    truncated = text.length > MID_RUN_MESSAGE_CHARS
    {
      id: message.obfuscated_id, author:, author_type: message.agent ? "agent" : (message.user ? "human" : "platform"),
      posted_at: message.created_at.iso8601(3), text: truncated ? text[0, MID_RUN_MESSAGE_CHARS] : text,
      truncated:, attachments: message.attachments.size
    }
  end

  def interaction_summary
    parts = [ trigger_kind.to_s.humanize ]
    parts << session_outcome.to_s.humanize if session_outcome.present?
    parts << "#{prompt_mode} prompt" if prompt_mode.present?
    parts.join(" · ")
  end

  def cache_read_tokens_from(usage)
    return usage["cache_read_input_tokens"] if usage.key?("cache_read_input_tokens")

    usage["cached_input_tokens"]
  end

  def uncached_input_tokens_from(usage, cache_creation_tokens:, cache_read_tokens:)
    return usage["uncached_input_tokens"] unless usage["uncached_input_tokens"].nil?
    return if usage["input_tokens"].nil? || cache_creation_tokens.nil? || cache_read_tokens.nil?

    usage["input_tokens"] - cache_creation_tokens - cache_read_tokens
  end

  def token_ratio(category_tokens)
    return if category_tokens.nil? || input_tokens.nil? || input_tokens.zero?

    category_tokens.to_f / input_tokens
  end

  def usage_complete_value(versioned_usage, usage)
    return usage["complete"] if usage.key?("complete")
    return true if versioned_usage && usage["scope"] == "invocation"

    nil
  end

  def derived_session_flag(session, outcome)
    session["outcome"] == outcome if session.key?("outcome")
  end

  # Every path that ends a run sets finished_at, including errors and
  # timeouts, so the check can't be skipped by the run that needed it.
  def enqueue_follow_through_check
    return unless FollowThroughCheck.checkable?(self)

    FollowThroughCheckJob.set(wait: FollowThroughCheckJob::DELAY).perform_later(id)
  rescue StandardError => error
    Rails.logger.warn("Follow-through check enqueue failed for interaction #{id}: #{error.class}")
  end

  # A run ending in a rhythm's chat may close its opening round (RhythmTidy).
  def enqueue_rhythm_tidy_check
    occurrence = RhythmTidy.for_chat(chat)
    return unless occurrence && occurrence.tidy_asked_at.nil?

    RhythmTidyCheckJob.set(wait: RhythmTidyCheckJob::DELAY).perform_later(occurrence.id)
  rescue StandardError => error
    Rails.logger.warn("Rhythm tidy check enqueue failed for interaction #{id}: #{error.class}")
  end

  def enqueue_oom_check
    return unless ended_badly?

    RuntimeOomCheckJob.perform_later(id)
  rescue StandardError => error
    Rails.logger.warn("OOM check enqueue failed for interaction #{id}: #{error.class}")
  end

  # A request that arrived while this run was busy waits as a PendingWake;
  # this run ending is what releases it. Enqueued unconditionally (the job
  # takes the chat lock before looking), so a wake whose queue! had not yet
  # committed is still found.
  def enqueue_pending_wake_release
    # A quiet wake is recorded without a chat; the room it held is in its
    # conversation id.
    held_chat_id = chat_id || Chat.decode_id(conversation_obfuscated_id)
    PendingWakeJob.set(wait: PendingWakeJob::DELAY).perform_later(held_chat_id, agent_id) if held_chat_id
  rescue StandardError => error
    Rails.logger.warn("Pending wake release enqueue failed for interaction #{id}: #{error.class}")
  end

  def sync_message_handoffs
    MessageHandoff.enqueue_sync(chat_id: chat_id, agent_id: agent_id)
  end

  def broadcast_agent_runtime_interactions_refresh
    return if live_activity? && !destroyed? && previous_changes.keys.intersect?(%w[id finished_at execution_state quiet_reason]) == false

    ActionCable.server.broadcast(
      "Agent:#{agent.obfuscated_id}",
      { action: "refresh", prop: "runtime_interactions" }
    )
    if previous_changes.key?("finished_at")
      ActionCable.server.broadcast(
        "Agent:#{agent.obfuscated_id}",
        { action: "refresh", prop: "cost_report" }
      )
    end

    if chat
      ActionCable.server.broadcast(
        "Account:#{chat.account.obfuscated_id}",
        { action: "refresh", prop: "chats" }
      )
      ActionCable.server.broadcast(
        "Chat:#{chat.obfuscated_id}",
        { action: "refresh", prop: "runtime_interactions" }
      )
      RoomActivity.refresh_for(chat.account)
    end

    broadcast_linked_message_refresh if previous_changes.key?("finished_at")
  end

  def broadcast_linked_message_refresh
    linked_chat = chat || obvious_wake_response_chat
    return unless linked_chat

    ActionCable.server.broadcast(
      "Chat:#{linked_chat.obfuscated_id}",
      { action: "refresh", prop: "messages" }
    )
    ActionCable.server.broadcast(
      "Chat:#{linked_chat.obfuscated_id}",
      { action: "refresh", prop: "cost_breakdown" }
    )
  end

  def obvious_wake_response_chat
    return unless trigger_kind == "wake" && agent && started_at && finished_at

    explicit = linked_messages.limit(2).to_a
    return explicit.first.chat if explicit.one?
    return if explicit.any?

    messages = Message.joins(:chat)
      .where(chats: { account_id: agent.account_id })
      .where(role: "assistant", agent: agent)
      .where(runtime_interaction_id: nil)
      .where(created_at: started_at..(finished_at + 30.seconds))
      .limit(2)
      .to_a

    messages.first.chat if messages.one?
  end

  def elapsed_ms
    return unless started_at

    ((Time.current - started_at) * 1000).round
  end

  def running?
    finished_at.blank?
  end

  def posted_assistant_message?
    return false unless chat && agent && started_at

    upper_bound = finished_at || Time.current
    chat.messages
      .where(role: "assistant", agent: agent)
      .where(created_at: started_at..(upper_bound + 30.seconds))
      .exists?
  end

  def chat_activity_status
    return "running" if running?
    return "failed" if error_message.present? || transport_status.to_i >= 400 || runtime_returncode.to_i.nonzero?

    "completed_without_reply"
  end

  def chat_activity_status_label
    return "ran out of memory" if chat_activity_status == "failed" && ran_out_of_memory?

    case chat_activity_status
    when "running"
      "is running"
    when "failed"
      "finished with an error"
    else
      "completed without posting a reply"
    end
  end

end
