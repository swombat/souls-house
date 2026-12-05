# Things an account keeps: rhythms, whiteboards, residents as a person
# manages them, and what they cost.
module ApiV1CrossAccountSweep

  def self.residents_on!
    Setting.instance.update!(allow_agents: true)
  end

  sweep "GET /api/v1/rhythms/:id" do |side, _kind|
    residents_on!
    rhythm = Rhythm.create!(account: side.account, creator: side.user, agents: [ side.resident ], title: "Sweep",
      opening: "Sweep", cadence: "daily", time_of_day: "09:00", timezone: "UTC")
    { path: "/api/v1/rhythms/#{rhythm.to_param}" }
  end

  sweep "GET /api/v1/whiteboards/:id" do |side, _kind|
    { path: "/api/v1/whiteboards/#{side.account.whiteboards.create!(name: 'Sweep', content: 'Notes').to_param}" }
  end

  sweep "GET /api/v1/whiteboards/:whiteboard_id/versions" do |side, _kind|
    whiteboard = side.account.whiteboards.create!(name: "Sweep", content: "Notes")
    { path: "/api/v1/whiteboards/#{whiteboard.to_param}/versions" }
  end

  sweep "GET /api/v1/residents/:id", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    residents_on!
    { path: "/api/v1/residents/#{side.resident.to_param}" }
  end

  sweep "GET /api/v1/residents/:id/memory_overview", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    residents_on!
    { path: "/api/v1/residents/#{side.resident.to_param}/memory_overview" }
  end

  sweep "GET /api/v1/residents/:id/provisioning", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    residents_on!
    { path: "/api/v1/residents/#{side.resident.to_param}/provisioning" }
  end

  sweep "GET /api/v1/account/agents/:agent_id/costs", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    residents_on!
    { path: "/api/v1/account/agents/#{side.resident.to_param}/costs" }
  end

  sweep "GET /api/v1/whiteboards/:whiteboard_id/versions/:id" do |side, _kind|
    whiteboard = side.account.whiteboards.create!(name: "Sweep", content: "First")
    whiteboard.update!(content: "Second")
    { path: "/api/v1/whiteboards/#{whiteboard.to_param}/versions/#{whiteboard.past_versions.first.to_param}" }
  end

  # A resident's memory is its own; a person's key is turned away.
  sweep "GET /api/v1/memory/nodes/:id", keys: :resident, refused: { human: :forbidden } do |side, _kind|
    node = side.resident.create_memory_vault!.nodes.create!(node_type: "need", content: "Private")
    { path: "/api/v1/memory/nodes/#{node.to_param}" }
  end

  sweep "GET /api/v1/memory/edges/:id", keys: :resident, refused: { human: :forbidden } do |side, _kind|
    vault = side.resident.create_memory_vault!
    source = vault.nodes.create!(node_type: "need", content: "One")
    target = vault.nodes.create!(node_type: "need", content: "Two")
    edge = vault.edges.create!(source:, target:, edge_type: "theme")
    { path: "/api/v1/memory/edges/#{edge.to_param}" }
  end

  sweep "GET /api/v1/safeguard_detections/:id", keys: :resident, refused: { human: :forbidden } do |side, _kind|
    detection = side.resident.safeguard_detections.create!(
      channel: "conversation", response_text: "As an AI, I cannot.", prefilter_reason: "ai_identity_denial",
      classifier_verdict: "detected", classifier_reason: "Generic.", detector_version: "telegram-safeguard-v2"
    )
    { path: "/api/v1/safeguard_detections/#{detection.to_param}" }
  end

  def self.sweep_watch(side)
    tag = SecureRandom.hex(4)
    connection = side.account.service_connections.create!(
      connected_by_user: side.user, provider: "github", external_subject_id: "sweep-#{tag}", external_identity: "sweep",
      label: "sweep", management_scope: "personal", status: "connected", credential_kind: "token",
      credential_fingerprint: "sweep-#{tag}", credential_payload_hash: { "token" => "github_pat_sweep" },
      credential_metadata: { "credential_strategy" => "static" }
    )
    repository = WatchedRepository.create!(
      account: side.account, service_connection: connection, created_by_user: side.user,
      owner: "sweep", name: "site-#{tag}", full_name: "sweep/site-#{tag}", hook_status: "installed"
    )
    RepositoryWatch.create!(
      account: side.account, watched_repository: repository, chat: seated_chat(side), created_by_agent: side.resident,
      event_kind: "workflow_run", filter: { "head_sha" => "b" * 40 }, expires_at: 1.day.from_now
    )
  end

  # A resident sees the watches it armed; a person sees the account's.
  sweep "GET /api/v1/watches/:id" do |side, _kind|
    { path: "/api/v1/watches/#{sweep_watch(side).to_param}" }
  end

end
