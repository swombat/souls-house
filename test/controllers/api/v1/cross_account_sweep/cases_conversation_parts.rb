# What hangs off a conversation: its people, model, stones, drafts, bookmarks.
module ApiV1CrossAccountSweep

  # A conversation in the side's account with its resident seated.
  def self.seated_chat(side)
    chat = side.account.chats.create!(model_id: "openrouter/auto", title: "Sweep #{side.name}")
    chat.agents << side.resident
    chat
  end

  sweep "GET /api/v1/conversations/:conversation_id/who" do |side, _kind|
    { path: "/api/v1/conversations/#{seated_chat(side).to_param}/who" }
  end

  # A person names the seat; a resident's key is its own seat.
  sweep "GET /api/v1/conversations/:conversation_id/model" do |side, kind|
    params = kind == :human ? { agent_id: side.resident.to_param } : {}
    { path: "/api/v1/conversations/#{seated_chat(side).to_param}/model", params: }
  end

  sweep "GET /api/v1/conversations/:conversation_id/changes", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    { path: "/api/v1/conversations/#{seated_chat(side).to_param}/changes", params: { since: 0 } }
  end

  sweep "GET /api/v1/conversations/:conversation_id/activity", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    { path: "/api/v1/conversations/#{seated_chat(side).to_param}/activity" }
  end

  sweep "GET /api/v1/conversations/:conversation_id/draft", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    { path: "/api/v1/conversations/#{seated_chat(side).to_param}/draft" }
  end

  sweep "GET /api/v1/conversations/:conversation_id/bookmark", keys: :resident, refused: { human: :forbidden } do |side, _kind|
    chat = seated_chat(side)
    chat.chat_agents.find_by!(agent: side.resident).create_agent_bookmark!(note: "Come back to this")
    { path: "/api/v1/conversations/#{chat.to_param}/bookmark" }
  end

  sweep "GET /api/v1/conversations/:conversation_id/stones" do |side, _kind|
    { path: "/api/v1/conversations/#{seated_chat(side).to_param}/stones" }
  end

  sweep "GET /api/v1/conversations/:conversation_id/stones/:id" do |side, _kind|
    chat = seated_chat(side)
    { path: "/api/v1/conversations/#{chat.to_param}/stones/#{chat.stones.create!.to_param}" }
  end

  sweep "GET /api/v1/conversations/:conversation_id/stones/:stone_id/revisions" do |side, _kind|
    chat = seated_chat(side)
    { path: "/api/v1/conversations/#{chat.to_param}/stones/#{chat.stones.create!.to_param}/revisions" }
  end

  sweep "GET /api/v1/account/conversations/:conversation_id/costs", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    { path: "/api/v1/account/conversations/#{seated_chat(side).to_param}/costs" }
  end

  sweep "GET /api/v1/conversations/:conversation_id/stones/:stone_id/revisions/:id" do |side, _kind|
    chat = seated_chat(side)
    stone = Stone.publish!(chat:, title: "Sweep", html: "<!doctype html><html><head><title>Sweep</title></head><body><p>Sweep</p></body></html>", author: side.user, public: true)
    { path: "/api/v1/conversations/#{chat.to_param}/stones/#{stone.to_param}/revisions/#{stone.stone_revisions.first.to_param}" }
  end

  sweep "GET /api/v1/conversations/:conversation_id/messages/:id/rich_ui" do |side, _kind|
    chat = seated_chat(side)
    message = chat.messages.create!(content: "Sweep", role: "user", user: side.user)
    { path: "/api/v1/conversations/#{chat.to_param}/messages/#{message.to_param}/rich_ui" }
  end

  # The owner is redirected to storage; the outsider must not learn the URL.
  sweep "GET /api/v1/conversations/:conversation_id/messages/:message_id/attachments/:id", own: :found do |side, _kind|
    chat = seated_chat(side)
    message = chat.messages.create!(content: "Sweep", role: "user", user: side.user)
    message.attachments.attach(io: StringIO.new("%PDF-1.4 sweep"), filename: "sweep.pdf", content_type: "application/pdf")
    { path: "/api/v1/conversations/#{chat.to_param}/messages/#{message.to_param}/attachments/#{message.attachments_attachments.first.to_param}" }
  end

end
