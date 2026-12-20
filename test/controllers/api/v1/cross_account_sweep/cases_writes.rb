# Writes that take an id from the URL. Each names its effect, checked after
# the owner's identical request; the outsider's attempt must change nothing.
module ApiV1CrossAccountSweep

  def self.sweep_whiteboard(side)
    side.account.whiteboards.create!(name: "Sweep", content: "Before")
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/whiteboards/:id" do |side, _kind|
      whiteboard = sweep_whiteboard(side)
      { path: "/api/v1/whiteboards/#{whiteboard.to_param}",
        params: { content: "After", lock_version: whiteboard.lock_version },
        effect: -> { whiteboard.reload.content == "After" } }
    end
  end

  sweep "DELETE /api/v1/whiteboards/:id", keys: :human, refused: { resident: :forbidden }, own: :no_content do |side, _kind|
    residents_on!
    whiteboard = sweep_whiteboard(side)
    { path: "/api/v1/whiteboards/#{whiteboard.to_param}", effect: -> { !Whiteboard.active.exists?(whiteboard.id) } }
  end

  # A resident may manage a rhythm it created (Rhythm#manageable_by_agent?),
  # so a resident's case is the resident's own rhythm (Reed).
  def self.sweep_rhythm(side, kind = :human)
    residents_on!
    creator = kind == :resident ? { creator_agent: side.resident } : { creator: side.user }
    Rhythm.create!(account: side.account, agents: [ side.resident ], title: "Sweep",
      opening: "Sweep", cadence: "daily", time_of_day: "09:00", timezone: "UTC", **creator)
  end

  sweep "DELETE /api/v1/rhythms/:id", own: :no_content do |side, kind|
    rhythm = sweep_rhythm(side, kind)
    { path: "/api/v1/rhythms/#{rhythm.to_param}", effect: -> { !Rhythm.exists?(rhythm.id) } }
  end

  sweep "POST /api/v1/rhythms/:id/pause" do |side, _kind|
    rhythm = sweep_rhythm(side)
    { path: "/api/v1/rhythms/#{rhythm.to_param}/pause", params: { reason: "Sweep" }, effect: -> { rhythm.open_holds.exists? } }
  end

  sweep "DELETE /api/v1/memory/nodes/:id", keys: :resident, refused: { human: :forbidden } do |side, _kind|
    node = side.resident.create_memory_vault!.nodes.create!(node_type: "need", content: "Private")
    { path: "/api/v1/memory/nodes/#{node.to_param}", headers: -> { { "Idempotency-Key" => SecureRandom.uuid } },
      effect: -> { !node.class.exists?(node.id) } }
  end

  sweep "DELETE /api/v1/commitments/:id", keys: :resident, refused: { human: :forbidden } do |side, _kind|
    chat = seated_chat(side)
    commitment = Commitment.create!(agent: side.resident, source_chat: chat, text: "Come back", due_at: 1.hour.from_now)
    { path: "/api/v1/commitments/#{commitment.to_param}", effect: -> { commitment.reload.status != "scheduled" } }
  end

  # Revoking a key: the owner's second key, never the one acting.
  sweep "DELETE /api/v1/account/api_keys/:id", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    spare = ApiKey.generate_for(side.user, name: "sweep spare", account: side.account)
    { path: "/api/v1/account/api_keys/#{spare.to_param}", effect: -> { !ApiKey.exists?(spare.id) } }
  end

  sweep "DELETE /api/v1/account/members/:id", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    side.account.update!(granted_plan: "partners")
    member = User.create!(email_address: "member-#{SecureRandom.hex(4)}@sweep.test", password: "sweep-password-123")
    membership = Membership.create!(account: side.account, user: member, role: :member, confirmed_at: 1.day.ago)
    { path: "/api/v1/account/members/#{membership.to_param}", effect: -> { !Membership.exists?(membership.id) } }
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/account/members/:id", keys: :human, refused: { resident: :forbidden } do |side, _kind|
      side.account.update!(granted_plan: "partners")
      member = User.create!(email_address: "member-#{SecureRandom.hex(4)}@sweep.test", password: "sweep-password-123")
      membership = Membership.create!(account: side.account, user: member, role: :member, confirmed_at: 1.day.ago)
      { path: "/api/v1/account/members/#{membership.to_param}", params: { role: "admin" },
        effect: -> { membership.reload.role == "admin" } }
    end
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/conversations/:id" do |side, _kind|
      chat = seated_chat(side)
      { path: "/api/v1/conversations/#{chat.to_param}", params: { title: "Renamed" }, effect: -> { chat.reload.title == "Renamed" } }
    end

    sweep "#{verb} /api/v1/conversations/:conversation_id/messages/:id", keys: :human, refused: { resident: :forbidden } do |side, _kind|
      chat = seated_chat(side)
      message = chat.messages.create!(content: "Before", role: "user", user: side.user)
      { path: "/api/v1/conversations/#{chat.to_param}/messages/#{message.to_param}", params: { content: "After" },
        effect: -> { message.reload.content == "After" } }
    end
  end

  sweep "DELETE /api/v1/conversations/:conversation_id/messages/:id", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    chat = seated_chat(side)
    message = chat.messages.create!(content: "Sweep", role: "user", user: side.user)
    { path: "/api/v1/conversations/#{chat.to_param}/messages/#{message.to_param}", effect: -> { message.reload.discarded? } }
  end

  sweep "DELETE /api/v1/conversations/:conversation_id/stones/:id", own: :no_content do |side, _kind|
    chat = seated_chat(side)
    stone = Stone.publish!(chat:, title: "Sweep", html: "<!doctype html><html><head><title>Sweep</title></head><body><p>Sweep</p></body></html>",
      author: side.user, public: true)
    { path: "/api/v1/conversations/#{chat.to_param}/stones/#{stone.to_param}", effect: -> { stone.reload.withdrawn? } }
  end

  sweep "DELETE /api/v1/watches/:id" do |side, _kind|
    watch = sweep_watch(side)
    { path: "/api/v1/watches/#{watch.to_param}", effect: -> { watch.reload.cancelled_at.present? } }
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/residents/:id", keys: :human, refused: { resident: :forbidden } do |side, _kind|
      residents_on!
      { path: "/api/v1/residents/#{side.resident.to_param}", params: { agent: { name: "Renamed" } },
        effect: -> { side.resident.reload.name == "Renamed" } }
    end
  end

  # Disables, as the web does.
  sweep "DELETE /api/v1/residents/:id", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    residents_on!
    { path: "/api/v1/residents/#{side.resident.to_param}", effect: -> { !side.resident.reload.active? } }
  end

  # Streams are keyed by stream_key and belong to their subject.
  def self.sweep_stream(side)
    DeviceStream.create!(account: side.account, subject_user: side.user, name: "Sweep")
  end

  sweep "GET /api/v1/device_streams/:id", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    { path: "/api/v1/device_streams/#{sweep_stream(side).stream_key}" }
  end

  sweep "DELETE /api/v1/device_streams/:id", keys: :human, refused: { resident: :forbidden }, own: :no_content do |side, _kind|
    stream = sweep_stream(side)
    { path: "/api/v1/device_streams/#{stream.stream_key}", effect: -> { stream.reload.erased_at.present? } }
  end

end
