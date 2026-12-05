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

end
