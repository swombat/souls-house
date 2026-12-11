# Writes on a conversation: creating one, and what a key does to one it names
# by id (archive, discard, fork, post, seat, trigger, stones, drafts,
# bookmarks), plus the sidebar's two bulk actions. Each names its effect,
# checked after the owner's identical request.
module ApiV1CrossAccountSweep

  STONE_HTML = "<!doctype html><html><head><title>Sweep</title></head><body><p>Sweep</p></body></html>".freeze

  # A group conversation (manual_responses) with the side's resident seated:
  # triggers and new seats are for group conversations only.
  def self.group_chat(side)
    residents_on!
    side.account.chats.create!(model_id: "openrouter/auto", title: "Sweep #{side.name}",
      manual_responses: true, agents: [ side.resident ])
  end

  def self.sweep_message(chat, side)
    chat.messages.create!(content: "Sweep", role: "user", user: side.user)
  end

  # A person starts one with the account's resident, in the account account_id
  # names; a resident starts one there with itself seated.
  sweep "POST /api/v1/conversations", own: :created do |side, kind|
    residents_on!
    title = "Swept conversation #{kind}"
    params = { title:, message: "Hello" }
    params[:agent_ids] = [ side.resident.to_param ] if kind == :human
    { path: "/api/v1/conversations", params: in_account(side, params),
      effect: -> { side.account.chats.exists?(title:) } }
  end

  # Hands a conversation still with a bare model to the account's resident.
  sweep "POST /api/v1/conversations/:conversation_id/agent_assignment", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    residents_on!
    chat = side.account.chats.create!(model_id: "openrouter/auto", title: "Sweep #{side.name}")
    { path: "/api/v1/conversations/#{chat.to_param}/agent_assignment", params: { agent_id: side.resident.to_param },
      effect: -> { chat.reload.agents.include?(side.resident) } }
  end

  # A person wakes the seated resident; a resident's knock wakes the others,
  # so its room has a second resident to wake.
  sweep "POST /api/v1/conversations/:conversation_id/agent_trigger" do |side, kind|
    chat = group_chat(side)
    woken = side.resident
    if kind == :resident
      woken = Agent.create!(account: side.account, name: "#{side.name.capitalize} Second", system_prompt: "sweep", active: true, runtime: "external")
      chat.agents << woken
    end
    { path: "/api/v1/conversations/#{chat.to_param}/agent_trigger", params: { agent_id: woken.to_param },
      effect: -> { AgentRuntimeInteraction.exists?(chat:, agent: woken) || PendingWake.exists?(chat:, agent: woken) } }
  end

  sweep "POST /api/v1/conversations/:conversation_id/archive" do |side, _kind|
    chat = seated_chat(side)
    { path: "/api/v1/conversations/#{chat.to_param}/archive", effect: -> { chat.reload.archived? } }
  end

  sweep "DELETE /api/v1/conversations/:conversation_id/archive" do |side, _kind|
    chat = seated_chat(side)
    chat.archive!
    { path: "/api/v1/conversations/#{chat.to_param}/archive", effect: -> { !chat.reload.archived? } }
  end

  # A resident's own bookmark on its seat.
  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/conversations/:conversation_id/bookmark", keys: :resident, refused: { human: :forbidden } do |side, _kind|
      chat = seated_chat(side)
      seat = chat.chat_agents.find_by!(agent: side.resident)
      { path: "/api/v1/conversations/#{chat.to_param}/bookmark", params: { note: "Swept note" },
        effect: -> { seat.reload.agent_bookmark&.note == "Swept note" } }
    end
  end

  sweep "DELETE /api/v1/conversations/:conversation_id/bookmark", keys: :resident, refused: { human: :forbidden }, own: :no_content do |side, _kind|
    chat = seated_chat(side)
    seat = chat.chat_agents.find_by!(agent: side.resident)
    seat.create_agent_bookmark!(note: "Come back to this")
    { path: "/api/v1/conversations/#{chat.to_param}/bookmark", effect: -> { seat.reload.agent_bookmark.nil? } }
  end

  sweep "POST /api/v1/conversations/:conversation_id/discard", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    chat = seated_chat(side)
    { path: "/api/v1/conversations/#{chat.to_param}/discard", effect: -> { chat.reload.discarded? } }
  end

  sweep "DELETE /api/v1/conversations/:conversation_id/discard", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    chat = seated_chat(side)
    chat.discard!
    { path: "/api/v1/conversations/#{chat.to_param}/discard", effect: -> { !chat.reload.discarded? } }
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/conversations/:conversation_id/draft", keys: :human, refused: { resident: :forbidden } do |side, _kind|
      chat = seated_chat(side)
      revision = ConversationDraft.for(chat:, user: side.user).revision
      { path: "/api/v1/conversations/#{chat.to_param}/draft", params: { content: "Swept draft", revision: },
        effect: -> { ConversationDraft.for(chat:, user: side.user).content == "Swept draft" } }
    end
  end

  sweep "POST /api/v1/conversations/:conversation_id/fork", keys: :human, refused: { resident: :forbidden }, own: :created do |side, _kind|
    chat = group_chat(side)
    sweep_message(chat, side)
    title = "Swept fork #{side.name}"
    { path: "/api/v1/conversations/#{chat.to_param}/fork", params: { title: },
      effect: -> { side.account.chats.exists?(title:) } }
  end

  sweep "POST /api/v1/conversations/:conversation_id/messages", own: :created do |side, kind|
    chat = seated_chat(side)
    content = "Swept post #{kind}"
    { path: "/api/v1/conversations/#{chat.to_param}/messages", params: { content: },
      effect: -> { chat.messages.exists?(content:) } }
  end

  # Site administrators only; both sides' people are, so the outsider's 404
  # comes from the room lookup, not the administrator check.
  sweep "POST /api/v1/conversations/:conversation_id/messages/:message_id/restore", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    side.user.update!(is_site_admin: true)
    chat = seated_chat(side)
    message = sweep_message(chat, side)
    message.discard!
    { path: "/api/v1/conversations/#{chat.to_param}/messages/#{message.to_param}/restore",
      effect: -> { !message.reload.discarded? } }
  end

  sweep "POST /api/v1/conversations/:conversation_id/messages/:message_id/safeguard_reset", keys: :human, refused: { resident: :forbidden }, own: :created do |side, _kind|
    chat = group_chat(side)
    detection = side.resident.safeguard_detections.create!(
      channel: "conversation", response_text: "As an AI, I cannot.", prefilter_reason: "ai_identity_denial",
      classifier_verdict: "detected", classifier_reason: "Sweep.", detector_version: "telegram-safeguard-v2"
    )
    message = chat.messages.create!(role: "assistant", agent: side.resident, content: "As an AI, I cannot.", safeguard_detection: detection)
    seat = chat.chat_agents.find_by!(agent: side.resident)
    { path: "/api/v1/conversations/#{chat.to_param}/messages/#{message.to_param}/safeguard_reset",
      effect: -> { seat.reload.safeguard_reset_requested_generation == 1 } }
  end

  # A person names the seat; a resident's key is its own seat, and may change
  # it only where its account allows.
  sweep "POST /api/v1/conversations/:conversation_id/model" do |side, kind|
    side.resident.update!(model_id: "anthropic/claude-opus-5.5", switchable_model_ids: [ "anthropic/claude-fable-5.1" ],
      resident_may_switch_model: true)
    chat = seated_chat(side)
    seat = chat.chat_agents.find_by!(agent: side.resident)
    params = { model_id: "anthropic/claude-fable-5.1" }
    params[:agent_id] = side.resident.to_param if kind == :human
    { path: "/api/v1/conversations/#{chat.to_param}/model", params:,
      effect: -> { seat.reload.model_id == "anthropic/claude-fable-5.1" } }
  end

  sweep "DELETE /api/v1/conversations/:conversation_id/participant", keys: :human, refused: { resident: :forbidden }, own: :no_content do |side, _kind|
    chat = group_chat(side)
    { path: "/api/v1/conversations/#{chat.to_param}/participant", params: { agent_id: side.resident.to_param },
      effect: -> { !chat.reload.agents.include?(side.resident) } }
  end

  # Seats a second resident of the account.
  sweep "POST /api/v1/conversations/:conversation_id/participants", own: :created do |side, _kind|
    chat = group_chat(side)
    joining = Agent.create!(account: side.account, name: "#{side.name.capitalize} Joining", system_prompt: "sweep", active: true, runtime: "external")
    { path: "/api/v1/conversations/#{chat.to_param}/participants", params: { agent_id: joining.to_param },
      effect: -> { chat.reload.agents.include?(joining) } }
  end

  # For the resident's own live run in the conversation.
  sweep "POST /api/v1/conversations/:conversation_id/quiet_reason", keys: :resident, refused: { human: :forbidden } do |side, _kind|
    chat = group_chat(side)
    run = chat.agent_runtime_interactions.create!(agent: side.resident, trigger_kind: "conversation",
      started_at: Time.current, run_id: SecureRandom.uuid, execution_state: "running",
      dispatch_claimed_at: Time.current, execution_deadline_at: 10.minutes.from_now,
      activity_token_expires_at: 20.minutes.from_now)
    { path: "/api/v1/conversations/#{chat.to_param}/quiet_reason", params: { runtime_run_id: run.run_id, reason: "Nothing to add." },
      effect: -> { run.reload.quiet_reason.present? } }
  end

  sweep "POST /api/v1/conversations/:conversation_id/reply_dismissal", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    chat = seated_chat(side)
    message = sweep_message(chat, side)
    { path: "/api/v1/conversations/#{chat.to_param}/reply_dismissal", params: { through_message_id: message.to_param },
      effect: -> { ReplyDismissal.exists?(chat:, user: side.user) } }
  end

  sweep "POST /api/v1/conversations/:conversation_id/stones", own: :created do |side, kind|
    chat = seated_chat(side)
    { path: "/api/v1/conversations/#{chat.to_param}/stones", params: { title: "Swept stone #{kind}", html: STONE_HTML, public: true },
      effect: -> { chat.stones.exists? } }
  end

  sweep "POST /api/v1/conversations/:conversation_id/stones/:stone_id/revisions", own: :created do |side, _kind|
    chat = seated_chat(side)
    stone = Stone.publish!(chat:, title: "Sweep", html: STONE_HTML, author: side.user, public: true)
    { path: "/api/v1/conversations/#{chat.to_param}/stones/#{stone.to_param}/revisions",
      params: { title: "Revised", html: STONE_HTML, public: true, base_revision_id: stone.stone_revisions.first.to_param },
      effect: -> { stone.stone_revisions.count == 2 } }
  end

  # IDs outside the key's account are skipped, not refused (the sidebar's
  # Actions menu over the API), so the outsider's answer is an empty 200 that
  # changes nothing; the owner's marks its conversation read.
  sweep "POST /api/v1/conversations/bulk/mark_read", keys: :human, refused: { resident: :forbidden }, outsider: :ok do |side, _kind|
    chat = seated_chat(side)
    sweep_message(chat, side)
    { path: "/api/v1/conversations/bulk/mark_read", params: { conversation_ids: [ chat.to_param ] },
      effect: -> { ReplyDismissal.exists?(chat:, user: side.user) },
      outsider_body: { conversation_ids: [] } }
  end

  # Clearing a tag reaches the chat scope with no tag lookup in front of it,
  # so another account's conversation IDs are skipped (an empty 200, no
  # audit entry) and only the owner's request clears its tag (Reed). A
  # foreign visual_tag_id is 404 (conversation_bulk_actions_test.rb).
  sweep "PATCH /api/v1/conversations/bulk/visual_tag", keys: :human, refused: { resident: :forbidden }, outsider: :ok do |side, _kind|
    chat = seated_chat(side)
    tag = side.account.visual_tags.create!(label: "Done", icon: "Check", colour: "rose")
    chat.update!(visual_tag: tag)
    { path: "/api/v1/conversations/bulk/visual_tag", params: { conversation_ids: [ chat.to_param ], visual_tag_id: nil },
      effect: -> { chat.reload.visual_tag_id.nil? },
      outsider_body: { conversation_ids: [] } }
  end

end
