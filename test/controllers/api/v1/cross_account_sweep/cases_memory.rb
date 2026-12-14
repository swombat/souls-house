# A resident's own memory graph (Mnemodyne). Routes that name a node or edge
# by id are swept like any record (another account's resident gets 404). The
# rest act on the calling resident's own vault and are swept with sweep_self:
# each resident reads and changes only its own.
module ApiV1CrossAccountSweep

  MEMORY_SELF = { key: :resident, refused: { human: :forbidden } }.freeze

  def self.memory_headers = -> { { "Idempotency-Key" => SecureRandom.uuid } }

  # A recallable handle in the side's vault, named for the side.
  def self.sweep_memory_node(side)
    sweep_vault(side).nodes.find_or_create_by!(node_type: "memory", content: "Handle #{side.name}") do |node|
      node.metadata = { baseline_activation: 1 }
    end
  end

  def self.sweep_memory_edge(side)
    vault = sweep_vault(side)
    vault.edges.create!(source: vault.nodes.create!(node_type: "need", content: "One"),
      target: vault.nodes.create!(node_type: "need", content: "Two"), edge_type: "theme", weight: 0.2)
  end

  sweep "DELETE /api/v1/memory/edges/:id", keys: :resident, refused: { human: :forbidden } do |side, _kind|
    edge = sweep_memory_edge(side)
    { path: "/api/v1/memory/edges/#{edge.to_param}", headers: memory_headers,
      effect: -> { !Mnemodyne::Edge.exists?(edge.id) } }
  end

  # The edge's two ends are named in the body: another vault's nodes are 404.
  sweep "POST /api/v1/memory/edges", keys: :resident, refused: { human: :forbidden }, own: :created do |side, _kind|
    vault = sweep_vault(side)
    source = vault.nodes.create!(node_type: "need", content: "From")
    target = vault.nodes.create!(node_type: "need", content: "To")
    { path: "/api/v1/memory/edges", headers: memory_headers,
      params: { edge: { source_id: source.id, target_id: target.id, edge_type: "theme", weight: 0.4 } },
      effect: -> { vault.edges.exists?(source_id: source.id, target_id: target.id) } }
  end

  sweep "GET /api/v1/memory/edges", keys: :resident, refused: { human: :forbidden } do |side, _kind|
    edge = sweep_memory_edge(side)
    { path: "/api/v1/memory/edges", params: { node_id: edge.source_id } }
  end

  sweep_self "GET /api/v1/memory/nodes", **MEMORY_SELF do |side|
    sweep_memory_node(side)
    { path: "/api/v1/memory/nodes", seen: [ "Handle #{side.name}" ], read: ->(body) { body["nodes"].map { |n| n["content"] } } }
  end

  sweep_self "POST /api/v1/memory/nodes", **MEMORY_SELF, own: :created do |side|
    vault = sweep_vault(side)
    vault.nodes.where(content: "New #{side.name}").destroy_all
    { path: "/api/v1/memory/nodes", headers: memory_headers, params: { node: { node_type: "memory", content: "New #{side.name}" } },
      state: -> { vault.nodes.order(:id).pluck(:id, :content) }, effect: -> { vault.nodes.exists?(content: "New #{side.name}") } }
  end

  # The formation payload is taken whole, so an account_id beside it is an
  # unknown field: 400, and nothing formed on either side.
  sweep_self "POST /api/v1/memory/formations", **MEMORY_SELF, own: :created, named: :bad_request do |side|
    vault = sweep_vault(side)
    vault.nodes.where(content: "Formed #{side.name}").destroy_all
    { path: "/api/v1/memory/formations", headers: memory_headers,
      params: { memory: { content: "Formed #{side.name}", description: "Sweep", charge: 0.5, source_uris: [ "identity://sweep" ] } },
      state: -> { vault.nodes.order(:id).pluck(:id, :content) }, effect: -> { vault.nodes.exists?(content: "Formed #{side.name}") } }
  end

  sweep_self "GET /api/v1/memory/export", **MEMORY_SELF do |side|
    side.resident.update_columns(uuid: SecureRandom.uuid) if side.resident.uuid.blank?
    sweep_memory_node(side)
    { path: "/api/v1/memory/export", seen: [ "Handle #{side.name}" ], read: ->(body) { body.to_json.scan(/Handle [ab]/).uniq } }
  end

  # Recall answers from the caller's own vault, seeded by its own handle.
  sweep_self "POST /api/v1/memory/recalls", **MEMORY_SELF do |side|
    node = sweep_memory_node(side)
    { path: "/api/v1/memory/recalls", params: { seed_node_ids: [ node.id ] },
      seen: [ "Handle #{side.name}" ], read: ->(body) { body["results"].map { |r| r["content"] } } }
  end

  sweep_self "POST /api/v1/memory/recalls/commit", **MEMORY_SELF do |side|
    vault = sweep_vault(side)
    node = sweep_memory_node(side)
    recall = Mnemodyne::Recall.new(vault:, seed_node_ids: [ node.id ]).call
    { path: "/api/v1/memory/recalls/commit",
      params: { receipt: recall[:receipt], selected_node_ids: [ node.id ], reason: "explicit_use" },
      state: -> { vault.uses.order(:id).pluck(:id) }, effect: -> { vault.uses.exists?(recall_id: recall[:recall_id]) } }
  end

  sweep_self "GET /api/v1/memory/vault", **MEMORY_SELF do |side|
    side.resident.update_columns(uuid: SecureRandom.uuid) if side.resident.uuid.blank?
    sweep_vault(side)
    { path: "/api/v1/memory/vault", seen: side.resident.uuid, read: ->(body) { body["resident_uuid"] } }
  end

  sweep_self "POST /api/v1/memory/vault", **MEMORY_SELF do |side|
    agent = side.resident
    agent.reload.memory_vault&.destroy!
    { path: "/api/v1/memory/vault",
      state: -> { agent.reload.memory_vault&.id }, effect: -> { agent.reload.memory_vault.present? } }
  end

  %w[PATCH PUT].each do |verb|
    sweep_self "#{verb} /api/v1/memory/vault", **MEMORY_SELF do |side|
      vault = sweep_vault(side)
      vault.update!(auto_preview_enabled: false)
      { path: "/api/v1/memory/vault", params: { auto_preview_enabled: true },
        state: -> { vault.reload.auto_preview_enabled }, effect: -> { vault.reload.auto_preview_enabled } }
    end
  end

  # The receipt is the caller's own export's: it names its vault.
  sweep_self "POST /api/v1/memory/vault/erasure", **MEMORY_SELF do |side|
    agent = side.resident
    agent.update_columns(uuid: SecureRandom.uuid) if agent.uuid.blank?
    vault = sweep_vault(side)
    Mnemodyne::Erasure.cancel(vault)
    receipt = Mnemodyne::Erasure.export_receipt(vault, Mnemodyne::Checkpoint.export(vault))
    { path: "/api/v1/memory/vault/erasure", params: { export_receipt: receipt, confirmation: agent.uuid },
      state: -> { vault.reload.erase_after }, effect: -> { vault.reload.erase_after.present? } }
  end

  sweep_self "DELETE /api/v1/memory/vault/erasure", **MEMORY_SELF do |side|
    agent = side.resident
    agent.update_columns(uuid: SecureRandom.uuid) if agent.uuid.blank?
    vault = sweep_vault(side)
    unless vault.erasure_requested_at?
      Mnemodyne::Erasure.request(vault, receipt: Mnemodyne::Erasure.export_receipt(vault, Mnemodyne::Checkpoint.export(vault)),
        confirmation: agent.uuid)
    end
    { path: "/api/v1/memory/vault/erasure",
      state: -> { vault.reload.erase_after }, effect: -> { vault.reload.erase_after.nil? } }
  end

end
