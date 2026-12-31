# One quiet turn before a sitting ends (jNzkVj; asked of the Nexus residents
# in YmKzLj before it was built).
#
# A resident's session in a conversation is retired once it has been idle for
# its idle limit, and nothing told the resident: the house only noticed when
# the next message arrived and started a fresh session, which is given the
# recent chat and none of the sitting's tool work. So, once per quiet spell,
# LEAD minutes before that limit, the house resumes the session for one turn
# and asks whether it wants to leave itself a note.
#
# - The turn is an ordinary resume, so the session's idle clock starts again:
#   if someone comes back within the limit, the sitting simply continues.
# - Once: the wake is itself the newest run on the session, so no second wake
#   follows it. Only a real turn opens another quiet spell.
# - The runtime keeps the reply as the note, in the resident's own home, and
#   reports only whether one was left (trigger_shim.py,
#   quiet_wake_house_response). It never starts a fresh session for this, nor
#   retires one for idleness, age or size. A resume that times out or fails
#   does retire the mapping, as after any turn.
# - Only a runtime that says it knows this kind of turn is sent one
#   (runtime_supports?): an older one would treat it as an ordinary turn and
#   hand the reply to the house.
# - Nothing is posted in the room, and no run card is shown there: the run is
#   recorded without a chat.
module QuietWake

  TRIGGER_KIND = "quiet_note".freeze
  REQUESTED_BY = "house quiet wake".freeze
  LEAD_MINUTES = 5
  # Below this an idle limit leaves no quiet spell worth the name.
  MINIMUM_IDLE_MINUTES = 15
  # Above this the wake would resume a session nobody has a warm cache for,
  # and the sweep would have to look back further than a day each minute.
  MAXIMUM_IDLE_MINUTES = 24.hours.in_minutes.to_i
  # The longest a turn may run (ChaosTriggerClient accepts up to a day).
  LONGEST_TURN = 24.hours

  module_function

  # The newest finished conversation turn of each session that has now been
  # quiet for its resident's idle limit less LEAD_MINUTES, and not yet for the
  # whole limit (past it the runtime would retire the session, not resume it).
  def due(now = Time.current)
    AgentRuntimeInteraction
      .joins(:agent)
      .merge(Agent.active.unpaused.not_billing_held.where(runtime: "external", persistent_session: true, quiet_wake_off_at: nil))
      .where(agents: { account_id: Account.enabled.select(:id) })
      # The room's own account too (a guest sits in someone else's), and a
      # room that can still be answered in: an archived one is never swept.
      .joins(:chat).where(chats: { account_id: Account.enabled.select(:id), archived_at: nil, discarded_at: nil })
      .where(agents: { session_idle_timeout_minutes: MINIMUM_IDLE_MINUTES..MAXIMUM_IDLE_MINUTES })
      # started_at is indexed and finished_at is not: this bounds the scan.
      .where("agent_runtime_interactions.started_at > ?", now - MAXIMUM_IDLE_MINUTES.minutes - LONGEST_TURN)
      .where(trigger_kind: "conversation", runtime_status: "ok")
      .where.not(chat_id: nil).where.not(chaos_session_id: nil).where.not(session_id: nil)
      .where("agent_runtime_interactions.finished_at <= ?::timestamptz - (agents.session_idle_timeout_minutes - ?) * interval '1 minute'", now, LEAD_MINUTES)
      .where("agent_runtime_interactions.finished_at > ?::timestamptz - agents.session_idle_timeout_minutes * interval '1 minute'", now)
      .where("NOT EXISTS (SELECT 1 FROM agent_runtime_interactions later WHERE later.agent_id = agent_runtime_interactions.agent_id " \
        "AND later.session_id = agent_runtime_interactions.session_id AND later.id > agent_runtime_interactions.id)")
  end

  def due?(source, now = Time.current) = due(now).exists?(id: source.id)

  # Sends the wake for one quiet sitting. Returns the recorded run, or nil
  # when the sitting is no longer due or the conversation has moved on.
  def deliver(source, now: Time.current)
    agent, chat = source.agent, source.chat
    return unless sitting_current?(source, agent, chat, now) && reachable?(agent)

    selection = resumable_selection(source, agent, chat) or return
    endpoint_url = Agents::Endpoint.url_for(agent)
    recorded = nil
    result = Agents::Sandbox.new(agent).with_runtime do
      # Asked of the runtime that is running now, not of what was deployed.
      next unless runtime_supports?(endpoint_url)

      send_wake(source, selection, endpoint_url) { |interaction| recorded = interaction }
    end
    result && recorded
  rescue NoLongerDue
    nil
  end

  # Still the newest turn of a sitting on this resident's own lane, in a room
  # it has sat in since before that turn began.
  def sitting_current?(source, agent, chat, now)
    due?(source, now) && chat&.respondable? && chat.agent_seated_for_request?(agent.id, source.started_at) &&
      source.session_id == ResidentFallback::Lane.session_id(agent, chat, fallback: false)
  end

  # A resident on its own VM is reached through its runner, which this turn
  # does not travel by yet, and its runtime cannot be asked what it knows.
  def reachable?(agent)
    agent.trigger_bearer_token.present? && !agent.offline? && !Agents::RemoteRuntime.remote?(agent)
  end

  # The model this conversation would run on now, or nil when the wake should
  # not go. The wake resumes a sitting, so it goes only when that is still the
  # model the sitting ran on; a changed or unavailable selection is left for
  # the next real turn. A paid model runs for a person's own turns only.
  def resumable_selection(source, agent, chat)
    selection = Agents::ModelSelection.for(agent, chat: chat)
    return unless selection.ok? && !selection.paid?
    return unless selection.provider == source.provider && selection.model == source.model
    return if Agents::AllowanceBrake.check(agent, model_id: selection.model_id, essential: false, notify: false).braked?

    selection
  end

  def send_wake(source, selection, endpoint_url)
    agent, chat = source.agent, source.chat
    request = prompt(agent: agent, chat: chat, source: source)
    sitting = { session_id: source.session_id, provider: source.provider, model: source.model }
    AgentRuntimeInteraction.record_trigger!(
      agent: agent, chat: nil, trigger_kind: TRIGGER_KIND, conversation_id: chat.to_param, requested_by: REQUESTED_BY,
      endpoint_url: endpoint_url, request_text: request, provider_auth_mode: source.provider_auth_mode,
      admission: -> { admit!(source, agent, chat) }, **sitting
    ) do |interaction|
      yield interaction
      # No activity reporter: what the resident says here is not narrated
      # to the house.
      ChaosTriggerClient.new(endpoint_url, agent.trigger_bearer_token).request_response(
        interaction: interaction, conversation_id: chat.to_param, requested_by: REQUESTED_BY,
        trigger_kind: TRIGGER_KIND, request: request, persistent_session: true,
        session_policy: agent.runtime_session_policy, reasoning_effort: selection.reasoning_effort,
        trigger_payload: generation_payload(agent, chat), auth_mode: source.provider_auth_mode,
        runtime_timeout_secs: agent.runtime_timeout_secs, **sitting
      )
    end
  end

  # Without the conversation's freshness generation the runtime reads 0 and
  # treats any room that has ever had a fresh start as due another.
  def generation_payload(agent, chat)
    generation = ResidentFallback::Lane.freshness_generation(agent, chat)
    { runtime_session_generation: generation } if generation.positive?
  end

  # Raised inside record_trigger!, under the room and resident locks, when
  # readying the runtime took long enough for the sitting to stop being due.
  class NoLongerDue < StandardError; end

  # Called by record_trigger! inside its transaction, before it takes the
  # resident's lock: room first, then resident, the order a real turn uses.
  def admit!(source, agent, chat)
    chat.lock!(PendingWake::DECISION_LOCK)
    agent.lock!(PendingWake::DECISION_LOCK)
    # Seated since before the sitting's turn began: a seat removed and given
    # again is a new seat, and does not inherit the old one's wake (Mira).
    still = due?(source) && chat.respondable? && chat.agent_seated_for_request?(agent.id, source.started_at) &&
      !chat.agent_response_active?(agent)
    raise NoLongerDue unless still
  end

  # A quiet wake holds the sitting's session while it runs, and is recorded
  # without a chat, so the room cannot see it among its own runs. Asked by
  # Chat#agent_response_active?: a message that arrives meanwhile is held as a
  # pending wake, not sent into a busy session (Reed, YWdRzZ).
  def in_flight?(agent, chat)
    wakes = AgentRuntimeInteraction.where(agent: agent, trigger_kind: TRIGGER_KIND, conversation_obfuscated_id: chat.to_param, finished_at: nil)
    wakes.each(&:reconcile_activity!)
    wakes.active.exists?
  end

  # True only when the running runtime lists this trigger kind on its health
  # check. No answer, an old runtime or a malformed body all mean no.
  def runtime_supports?(endpoint_url)
    uri = URI("#{endpoint_url.to_s.delete_suffix('/')}/health")
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 5, read_timeout: 5) do |http|
      http.get(uri.request_uri)
    end
    return false unless response.code == "200" && response.body.to_s.bytesize <= 64.kilobytes

    body = JSON.parse(response.body)
    body.is_a?(Hash) && Array(body["capabilities"]).include?(TRIGGER_KIND)
  rescue StandardError
    false
  end

  def prompt(agent:, chat:, source:)
    minutes = agent.session_idle_timeout_minutes - LEAD_MINUTES
    replies = replies_since(agent: agent, chat: chat, source: source)
    lines = [
      "It's been quiet here for #{minutes} minutes. Want to leave yourself a note for next time? Nothing is fine.",
      "",
      "This is #{Setting.instance.site_name}, not a person, about the conversation \"#{chat.title_or_default}\" (#{chat.to_param}). " \
        "Nobody is waiting on this turn and nothing from it is posted in the room.",
      "",
      "- Someone may pick this conversation up again, or not. Either way this session stays available for about another " \
        "#{agent.session_idle_timeout_minutes} minutes, with everything you had open still in view. This is asked once per quiet spell.",
      "- If there is something you were leaving till later, the last thing you say in this turn is the note. " \
        "It is not a recap and not a list of what you owe.",
      # Wing's sentence (YmKzLj), which all four Nexus residents asked for in place of "only you".
      "- Who can see it: your final reply is saved unencrypted in your home, included in backups, and kept in the " \
        "session transcript. The house gets only whether you left a note. So your account owner and the room are not " \
        "shown it, and whoever runs the server your home is on, or holds its backups, could read it.",
      "- It is handed back to you only if your next turn here starts in a fresh session, marked as your own words from " \
        "before the break. If this session carries on, it is dropped: you will already have it in view.",
      "- To leave nothing, reply `nothing`."
    ]
    if replies.positive?
      lines << "- #{replies} #{'reply'.pluralize(replies)} since your turn, if you want to read #{replies == 1 ? 'it' : 'them'}: " \
        "`curl -s -H \"Authorization: Bearer $SOULSHOUSE_BEARER_TOKEN\" \"$SOULSHOUSE_APP_URL/api/v1/conversations/#{chat.to_param}\"`. " \
        "Nobody called you back; reading them is up to you."
    end
    lines << "- To stop these: `soulshouse-quiet-wake off` (and `on` to have them again)."
    lines.join("\n")
  end

  def replies_since(agent:, chat:, source:)
    return 0 unless source.last_included_message_id

    chat.messages.kept.for_transcript.where("messages.id > ?", source.last_included_message_id)
      .where("messages.agent_id IS DISTINCT FROM ?", agent.id).count
  end

end
