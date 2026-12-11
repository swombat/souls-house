# Routes that act on the caller itself: a resident's own settings under
# /api/v1/agent, the computers that grant a resident something, a person's own
# account list. Swept with sweep_self (support.rb): each caller reads and
# changes only its own, and naming the other side's account changes nothing.
# GET /api/v1/agent/github_import_approval stays in NOT_SWEPT: its import
# fixture lives in one shared account.
module ApiV1CrossAccountSweep

  AVATAR_PNG = Rails.root.join("test/fixtures/files/test_avatar.png")

  # The house's image fetch, stubbed: answers with the test picture and records
  # each address it was asked for (the case's outbound: trace).
  def self.fetched_avatar(calls) = ->(url) {
    calls << url
    RemoteImageFetch::Result.new(io: StringIO.new(File.binread(AVATAR_PNG)), filename: "a.png", content_type: "image/png")
  }

  # ElevenLabs answers nothing from a test: no catalogue, every voice allowed.
  def self.quiet_voices = ->(request) {
    ElevenLabsVoices.stub(:catalogue, []) { ElevenLabsVoices.stub(:library, ->(_) { [] }) { ElevenLabsVoices.stub(:offerable?, true) { request.call } } }
  }

  RESIDENT_SELF = { key: :resident, refused: { human: :forbidden } }.freeze

  sweep_self "GET /api/v1/agent/heartbeat_note", **RESIDENT_SELF do |side|
    side.resident.update!(heartbeat_note: "Note #{side.name}")
    { path: "/api/v1/agent/heartbeat_note", seen: "Note #{side.name}", read: ->(body) { body["heartbeat_note"] } }
  end

  sweep_self "PUT /api/v1/agent/heartbeat_note", **RESIDENT_SELF do |side|
    agent = side.resident
    agent.update!(heartbeat_note: "Old #{side.name}")
    { path: "/api/v1/agent/heartbeat_note", params: { note: "New #{side.name}" },
      state: -> { agent.reload.heartbeat_note }, effect: -> { agent.reload.heartbeat_note == "New #{side.name}" } }
  end

  sweep_self "DELETE /api/v1/agent/heartbeat_note", **RESIDENT_SELF, own: :no_content do |side|
    agent = side.resident
    agent.update!(heartbeat_note: "Old #{side.name}")
    { path: "/api/v1/agent/heartbeat_note", state: -> { agent.reload.heartbeat_note }, effect: -> { agent.reload.heartbeat_note.nil? } }
  end

  sweep_self "GET /api/v1/agent/hook_expectations", **RESIDENT_SELF do |side|
    event = HookPresence::EVENTS[side.name == "a" ? 0 : 1]
    side.resident.set_hook_expectation!(event, "off", source: "resident")
    { path: "/api/v1/agent/hook_expectations", seen: [ event ], read: ->(body) { body["hook_expectations"].keys } }
  end

  sweep_self "PATCH /api/v1/agent/hook_expectations", **RESIDENT_SELF do |side|
    agent = side.resident
    event = HookPresence::EVENTS.first
    agent.update!(hook_expectations: {})
    { path: "/api/v1/agent/hook_expectations", params: { event:, state: "off" },
      state: -> { agent.reload.hook_expectations }, effect: -> { agent.reload.hook_expectations&.dig(event, "state") == "off" } }
  end

  sweep_self "GET /api/v1/agent/appearance", **RESIDENT_SELF do |side|
    colour = Agent::VALID_COLOURS[side.name == "a" ? 0 : 1]
    side.resident.update!(colour:)
    { path: "/api/v1/agent/appearance", seen: colour, read: ->(body) { body["colour"] } }
  end

  sweep_self "PATCH /api/v1/agent/appearance", **RESIDENT_SELF do |side|
    agent = side.resident
    colour = Agent::VALID_COLOURS[side.name == "a" ? 2 : 3]
    agent.update!(colour: Agent::VALID_COLOURS[side.name == "a" ? 0 : 1])
    { path: "/api/v1/agent/appearance", params: { colour: },
      state: -> { agent.reload.colour }, effect: -> { agent.reload.colour == colour } }
  end

  sweep_self "PATCH /api/v1/agent/avatar", **RESIDENT_SELF do |side|
    agent = side.resident
    agent.avatar.purge if agent.avatar.attached?
    calls = []
    { path: "/api/v1/agent/avatar", params: { url: "https://pics.example/#{side.name}.png" },
      around: ->(request) { RemoteImageFetch.stub(:call, fetched_avatar(calls)) { request.call } }, outbound: -> { calls },
      state: -> { agent.reload.avatar.attachment&.blob_id }, effect: -> { agent.reload.avatar.attached? } }
  end

  sweep_self "DELETE /api/v1/agent/avatar", **RESIDENT_SELF do |side|
    agent = side.resident
    agent.avatar.attach(io: File.open(AVATAR_PNG), filename: "#{side.name}.png", content_type: "image/png")
    { path: "/api/v1/agent/avatar",
      state: -> { agent.reload.avatar.attachment&.blob_id }, effect: -> { !agent.reload.avatar.attached? } }
  end

  sweep_self "GET /api/v1/agent/voice", **RESIDENT_SELF do |side|
    side.resident.update_column(:voice_id, "voice-#{side.name}")
    { path: "/api/v1/agent/voice", around: quiet_voices, seen: "voice-#{side.name}", read: ->(body) { body["voice_id"] } }
  end

  sweep_self "PATCH /api/v1/agent/voice", **RESIDENT_SELF do |side|
    agent = side.resident
    agent.update_column(:voice_id, "old-voice-#{side.name}")
    { path: "/api/v1/agent/voice", params: { voice_id: "new-voice-#{side.name}" }, around: quiet_voices,
      state: -> { agent.reload.voice_id }, effect: -> { agent.reload.voice_id == "new-voice-#{side.name}" } }
  end

  sweep_self "DELETE /api/v1/agent/voice", **RESIDENT_SELF do |side|
    agent = side.resident
    agent.update_column(:voice_id, "old-voice-#{side.name}")
    { path: "/api/v1/agent/voice", around: quiet_voices,
      state: -> { agent.reload.voice_id }, effect: -> { agent.reload.voice_id.nil? } }
  end

  sweep_self "GET /api/v1/agent/voice/delivery", **RESIDENT_SELF do |side|
    speed = side.name == "a" ? 0.8 : 1.1
    side.resident.update!(voice_delivery: { "speed" => speed })
    { path: "/api/v1/agent/voice/delivery", seen: speed, read: ->(body) { body.dig("delivery_override", "speed") } }
  end

  sweep_self "PUT /api/v1/agent/voice/delivery", **RESIDENT_SELF do |side|
    agent = side.resident
    agent.update!(voice_delivery: { "speed" => side.name == "a" ? 0.8 : 1.1 })
    speed = side.name == "a" ? 0.9 : 1.0
    { path: "/api/v1/agent/voice/delivery", params: { delivery: { speed: } },
      state: -> { agent.reload.voice_delivery }, effect: -> { agent.reload.voice_delivery == { "speed" => speed } } }
  end

  sweep_self "DELETE /api/v1/agent/voice/delivery", **RESIDENT_SELF do |side|
    agent = side.resident
    agent.update!(voice_delivery: { "speed" => side.name == "a" ? 0.8 : 1.1 })
    { path: "/api/v1/agent/voice/delivery",
      state: -> { agent.reload.voice_delivery }, effect: -> { agent.reload.voice_delivery.nil? } }
  end

  sweep_self "PATCH /api/v1/agent/activity_preferences", **RESIDENT_SELF do |side|
    agent = side.resident
    agent.update!(share_working_narration: false)
    { path: "/api/v1/agent/activity_preferences", params: { share_working_narration: true },
      state: -> { agent.reload.share_working_narration }, effect: -> { agent.reload.share_working_narration == true } }
  end

  sweep_self "GET /api/v1/agent/bookmarks", **RESIDENT_SELF do |side|
    seated_chat(side).chat_agents.find_by!(agent: side.resident).create_agent_bookmark!(note: "Bookmark #{side.name}")
    { path: "/api/v1/agent/bookmarks", seen: [ "Bookmark #{side.name}" ], read: ->(body) { body["bookmarks"].map { |b| b["note"] } } }
  end

  sweep_self "GET /api/v1/companion_devices", **RESIDENT_SELF do |side|
    device = sweep_companion_device(side)
    { path: "/api/v1/companion_devices", seen: [ device.to_param ], read: ->(body) { body["computers"].map { |d| d["id"] } } }
  end

  sweep_self "GET /api/v1/accounts", key: :human, refused: { resident: :forbidden }, named: :not_found do |side|
    { path: "/api/v1/accounts", seen: [ side.account.to_param ], read: ->(body) { body["accounts"].map { |a| a["id"] } } }
  end

end
