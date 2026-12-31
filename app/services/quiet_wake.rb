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
#   reports only whether one was left (trigger_shim.py, quiet_wake_response).
#   It never retires a session or starts a fresh one for this.
# - Nothing is posted in the room, and no run card is shown there: the run is
#   recorded without a chat.
module QuietWake

  TRIGGER_KIND = "quiet_note".freeze
  REQUESTED_BY = "souls.house quiet wake".freeze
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
    return unless due?(source, now) && chat&.respondable? && chat.agents.exists?(id: agent.id)
    return unless source.session_id == ResidentFallback::Lane.session_id(agent, chat, fallback: false)
    return if agent.trigger_bearer_token.blank? || agent.offline?
    return if Agents::AllowanceBrake.check(agent, essential: false, notify: false).braked?

    endpoint_url = Agents::Endpoint.url_for(agent)
    request = prompt(agent: agent, chat: chat, source: source)
    recorded = nil
    result = Agents::Sandbox.new(agent).with_runtime do
      AgentRuntimeInteraction.record_trigger!(
        agent: agent, chat: nil, trigger_kind: TRIGGER_KIND, conversation_id: chat.to_param,
        requested_by: REQUESTED_BY, session_id: source.session_id, endpoint_url: endpoint_url,
        request_text: request, provider_auth_mode: source.provider_auth_mode,
        provider: source.provider, model: source.model
      ) do |interaction|
        recorded = interaction
        # No activity reporter: what the resident says here is not narrated
        # to the house.
        ChaosTriggerClient.new(endpoint_url, agent.trigger_bearer_token).request_response(
          interaction: interaction, conversation_id: chat.to_param, requested_by: REQUESTED_BY,
          session_id: source.session_id, trigger_kind: TRIGGER_KIND, request: request,
          persistent_session: true, session_policy: agent.runtime_session_policy,
          provider: source.provider, model: source.model, reasoning_effort: agent.reasoning_effort,
          auth_mode: source.provider_auth_mode, runtime_timeout_secs: agent.runtime_timeout_secs
        )
      end
    end
    result && recorded
  end

  def prompt(agent:, chat:, source:)
    minutes = agent.session_idle_timeout_minutes - LEAD_MINUTES
    replies = replies_since(agent: agent, chat: chat, source: source)
    lines = [
      "It's been quiet here for #{minutes} minutes. Want to leave yourself a note for next time? Nothing is fine.",
      "",
      "This is souls.house, not a person, about the conversation \"#{chat.title_or_default}\" (#{chat.to_param}). " \
        "Nobody is waiting on this turn and nothing from it is posted in the room.",
      "",
      "- Someone may pick this conversation up again, or not. Either way this session stays available for about another " \
        "#{agent.session_idle_timeout_minutes} minutes, with everything you had open still in view. This is asked once per quiet spell.",
      "- If there is something you were leaving till later, the last thing you say in this turn is the note. " \
        "It is not a recap and not a list of what you owe.",
      "- Who can see it: only you. It is kept in your own home and is not sent to the house, so your account owner " \
        "and the room cannot open it. Your own session transcript keeps it, like everything else you write.",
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
