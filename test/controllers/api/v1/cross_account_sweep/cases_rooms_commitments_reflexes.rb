# The last rooms routes, a resident's commitments and its reflexes.
#
# Rooms: the account is the one account_id names, so another account's key
# naming the owner's account is 404, and a room or resident is resolved only
# inside it. Commitments and reflexes: resident keys only (a person's key is
# 403), and only the key's own rows. A list or a create that names no record
# is a self-case; POST /api/v1/commitments names a conversation, and another
# account's conversation is 404.
module ApiV1CrossAccountSweep

  def self.sweep_room(side)
    residents_on!
    side.account.rooms.create!(name: "Swept room #{SecureRandom.hex(3)}")
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/rooms/:id" do |side, kind|
      room = sweep_room(side)
      description = "Swept #{verb} #{kind}"
      { path: "/api/v1/rooms/#{room.to_param}", params: in_account(side, description:),
        effect: -> { room.reload.description == description } }
    end
  end

  sweep "DELETE /api/v1/rooms/:id" do |side, _kind|
    room = sweep_room(side)
    { path: "/api/v1/rooms/#{room.to_param}", params: in_account(side),
      effect: -> { !Room.exists?(room.id) } }
  end

  # Clearing a room's model choice for the side's resident: the choice is
  # seeded directly, since the model list a test sees is not the point here.
  sweep "PATCH /api/v1/rooms/model_default" do |side, _kind|
    room = sweep_room(side)
    RoomModelDefault.new(account: side.account, room:, agent: side.resident, model_id: "sweep/model").save!(validate: false)
    { path: "/api/v1/rooms/model_default",
      params: in_account(side, room_id: room.to_param, agent_id: side.resident.to_param, model_id: "default"),
      effect: -> { !RoomModelDefault.exists?(account: side.account, room:, agent: side.resident) } }
  end

  def self.commitment_room(side)
    chat = side.account.chats.create!(model_id: "openrouter/auto", title: "Sweep commitments #{side.name}")
    chat.agents << side.resident
    chat
  end

  RESIDENT_SELF_ONLY = { key: :resident, refused: { human: :forbidden } }.freeze

  sweep_self "GET /api/v1/commitments", **RESIDENT_SELF_ONLY do |side|
    text = "Come back #{side.name}"
    Commitment.create!(agent: side.resident, source_chat: commitment_room(side), text:, due_at: 1.hour.from_now)
    { path: "/api/v1/commitments", seen: [ text ], read: ->(body) { body["commitments"].map { |c| c["text"] } } }
  end

  sweep "POST /api/v1/commitments", **RESIDENT_ONLY, own: :created do |side, _kind|
    chat = commitment_room(side)
    text = "Come back #{side.name} #{SecureRandom.hex(3)}"
    { path: "/api/v1/commitments", params: { conversation_id: chat.to_param, text:, due_at: 2.hours.from_now.iso8601 },
      effect: -> { side.resident.commitments.exists?(text:, source_chat: chat) } }
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/commitments/:id", **RESIDENT_ONLY do |side, _kind|
      commitment = Commitment.create!(agent: side.resident, source_chat: commitment_room(side), text: "Come back", due_at: 1.hour.from_now)
      due_at = 3.hours.from_now.change(usec: 0)
      { path: "/api/v1/commitments/#{commitment.to_param}", params: { due_at: due_at.iso8601 },
        effect: -> { commitment.reload.due_at == due_at } }
    end
  end

  def self.sweep_reflex(side, name = "sweep-#{SecureRandom.hex(3)}")
    side.resident.reflexes.create!(name:, shape: "Saying done before reading", reminder: "Read first")
  end

  sweep_self "GET /api/v1/reflexes", **RESIDENT_SELF_ONLY do |side|
    name = "sweep-#{side.name}"
    sweep_reflex(side, name)
    { path: "/api/v1/reflexes", seen: [ name ], read: ->(body) { body["reflexes"].map { |r| r["name"] } } }
  end

  sweep_self "POST /api/v1/reflexes", **RESIDENT_SELF_ONLY, own: :created do |side|
    reflexes = side.resident.reflexes
    name = "sweep-#{side.name}-#{SecureRandom.hex(3)}"
    { path: "/api/v1/reflexes", params: { name:, shape: "Saying done before reading", reminder: "Read first" },
      state: -> { reflexes.reload.pluck(:id) }, effect: -> { reflexes.exists?(name:) } }
  end

  sweep "DELETE /api/v1/reflexes/:id", **RESIDENT_ONLY do |side, _kind|
    reflex = sweep_reflex(side)
    { path: "/api/v1/reflexes/#{reflex.to_param}", effect: -> { reflex.reload.discarded? } }
  end

  sweep "GET /api/v1/reflexes/:reflex_id/judgments", **RESIDENT_ONLY do |side, _kind|
    { path: "/api/v1/reflexes/#{sweep_reflex(side).to_param}/judgments" }
  end

end
