# Residents, conversations and what residents keep for themselves.
module ApiV1CrossAccountSweep

  # The route the 2026-12-05 test audit found answering any account's key.
  sweep "GET /api/v1/agents/:uuid/health" do |side, _kind|
    side.resident.update_columns(uuid: SecureRandom.uuid)
    { path: "/api/v1/agents/#{side.resident.uuid}/health" }
  end

  sweep "GET /api/v1/agents/:id" do |side, _kind|
    { path: "/api/v1/agents/#{side.resident.to_param}" }
  end

  sweep "GET /api/v1/conversations/:id" do |side, _kind|
    chat = side.account.chats.create!(model_id: "openrouter/auto", title: "Sweep #{side.name}")
    chat.agents << side.resident
    { path: "/api/v1/conversations/#{chat.to_param}" }
  end

  sweep "GET /api/v1/commitments/:id", keys: :resident, refused: { human: :forbidden } do |side, _kind|
    chat = side.account.chats.create!(model_id: "openrouter/auto", title: "Sweep #{side.name}")
    chat.agents << side.resident
    commitment = Commitment.create!(agent: side.resident, source_chat: chat, text: "Come back", due_at: 1.hour.from_now)
    { path: "/api/v1/commitments/#{commitment.to_param}" }
  end

end
