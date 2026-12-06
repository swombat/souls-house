# Rhythm writes by id, and a resident's own memory graph edits.
module ApiV1CrossAccountSweep

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/rhythms/:id" do |side, kind|
      rhythm = sweep_rhythm(side, kind)
      { path: "/api/v1/rhythms/#{rhythm.to_param}", params: { rhythm: { title: "After" } },
        effect: -> { rhythm.reload.title == "After" } }
    end
  end

  # Each kind releases its own hold: a person the human holds, a resident its own.
  sweep "POST /api/v1/rhythms/:id/resume" do |side, kind|
    rhythm = sweep_rhythm(side, kind)
    holder = kind == :resident ? side.resident : side.user
    raise "sweep: no hold to release" unless rhythm.pause!(holder:, reason: "Sweep").status == :held

    { path: "/api/v1/rhythms/#{rhythm.to_param}/resume", effect: -> { !rhythm.reload.held? } }
  end

  sweep "POST /api/v1/rhythms/:id/start", keys: :human, refused: { resident: :forbidden }, own: :created do |side, kind|
    rhythm = sweep_rhythm(side, kind)
    { path: "/api/v1/rhythms/#{rhythm.to_param}/start", params: { request_key: SecureRandom.hex(8) },
      effect: -> { rhythm.occurrences.exists? } }
  end

  # Join and leave are a resident's own seat; a person chooses residents on the
  # form. A rhythm needs one seat, so another resident holds it before the join.
  sweep "POST /api/v1/rhythms/:id/join", keys: :resident, refused: { human: :forbidden } do |side, _kind|
    residents_on!
    other = Agent.create!(account: side.account, name: "Other Resident", system_prompt: "sweep", active: true, runtime: "external")
    rhythm = Rhythm.create!(account: side.account, creator: side.user, agents: [ other ], title: "Sweep", opening: "Sweep",
      cadence: "daily", time_of_day: "09:00", timezone: "UTC")
    { path: "/api/v1/rhythms/#{rhythm.to_param}/join", effect: -> { rhythm.agents.reload.include?(side.resident) } }
  end

  sweep "POST /api/v1/rhythms/:id/leave", keys: :resident, refused: { human: :forbidden } do |side, _kind|
    rhythm = sweep_rhythm(side)
    { path: "/api/v1/rhythms/#{rhythm.to_param}/leave", effect: -> { !rhythm.agents.reload.include?(side.resident) } }
  end

  def self.sweep_vault(side)
    side.resident.memory_vault || side.resident.create_memory_vault!
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/memory/nodes/:id", keys: :resident, refused: { human: :forbidden } do |side, _kind|
      node = sweep_vault(side).nodes.create!(node_type: "need", content: "Before")
      { path: "/api/v1/memory/nodes/#{node.to_param}", params: { node: { content: "After" } },
        headers: -> { { "Idempotency-Key" => SecureRandom.uuid } }, effect: -> { node.reload.content == "After" } }
    end

    sweep "#{verb} /api/v1/memory/edges/:id", keys: :resident, refused: { human: :forbidden } do |side, _kind|
      vault = sweep_vault(side)
      source = vault.nodes.create!(node_type: "need", content: "One")
      target = vault.nodes.create!(node_type: "need", content: "Two")
      edge = vault.edges.create!(source:, target:, edge_type: "theme", weight: 0.2)
      { path: "/api/v1/memory/edges/#{edge.to_param}", params: { edge: { weight: 0.7 } },
        headers: -> { { "Idempotency-Key" => SecureRandom.uuid } }, effect: -> { edge.reload.weight.to_f == 0.7 } }
    end
  end

end
