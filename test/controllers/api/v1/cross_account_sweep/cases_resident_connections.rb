# A resident connecting a pasted-credentials service itself (#500), under
# /api/v1/resident/service_connections. Resident keys only (a person's key
# is 403), home account only: account_id naming any other account is 404,
# and a connection is found in the home account and only if this resident
# set it up. Another account's resident reaches none of the owner's.
module ApiV1CrossAccountSweep

  RESIDENT_ONLY = { keys: :resident, refused: { human: :forbidden } }.freeze

  def self.notice_room(side)
    side.account.chats.create!(model_id: "openrouter/auto", title: "Sweep connections #{side.name}", agents: [ side.resident ])
  end

  # Porkbun answers only this side's key: the owner's 201 means its own
  # credentials were checked, and the outsider must call nobody.
  def self.stub_porkbun(side, api_key)
    %w[/ping /domain/listAll].each do |endpoint|
      body = endpoint == "/ping" ? { status: "SUCCESS", account: side.name, scopes: [ "dns" ], credentialsValid: true } : { status: "SUCCESS", domains: [] }
      WebMock::API.stub_request(:post, "https://api.porkbun.com/api/json/v3#{endpoint}")
        .with(body: WebMock::API.hash_including(apikey: api_key))
        .to_return(status: 200, body: body.to_json, headers: { "Content-Type" => "application/json" })
    end
  end

  # A connection this side's resident set up itself, from pasted fields.
  def self.resident_connection(side)
    side.account.service_connections.create!(
      connected_by_user: side.user, connected_by_agent: side.resident, provider: "porkbun",
      external_subject_id: "porkbun-sweep-#{SecureRandom.hex(4)}", external_identity: side.name, label: "Sweep #{side.name}",
      management_scope: "personal", credential_kind: "token", credential_fingerprint: "sweep-#{SecureRandom.hex(4)}",
      credential_payload_hash: { "api_key" => "pk1_sweep", "secret_key" => "sk1_sweep" },
      credential_metadata: { "credential_strategy" => "static" }
    )
  end

  %w[/api/v1/resident/service_connections /api/v1/resident/service_connections/providers].each do |route|
    sweep "GET #{route}", **RESIDENT_ONLY do |side, _kind|
      resident_connection(side)
      { path: route, params: in_account(side) }
    end
  end

  sweep "POST /api/v1/resident/service_connections", **RESIDENT_ONLY, own: :created do |side, _kind|
    api_key = "pk1_sweep_#{SecureRandom.hex(4)}"
    stub_porkbun(side, api_key)
    { path: "/api/v1/resident/service_connections",
      params: in_account(side, provider: "porkbun", conversation_id: notice_room(side).to_param,
                               credentials: { api_key:, secret_key: "sk1_sweep" }),
      effect: -> { side.account.service_connections.exists?(provider: "porkbun", connected_by_agent: side.resident) } }
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/resident/service_connections/:id", **RESIDENT_ONLY do |side, _kind|
      connection = resident_connection(side)
      label = "Relabelled #{verb}"
      { path: "/api/v1/resident/service_connections/#{connection.public_id}", params: { label: },
        effect: -> { connection.reload.label == label } }
    end
  end

  sweep "DELETE /api/v1/resident/service_connections/:id", **RESIDENT_ONLY do |side, _kind|
    connection = resident_connection(side)
    { path: "/api/v1/resident/service_connections/#{connection.public_id}",
      params: { conversation_id: notice_room(side).to_param },
      effect: -> { !ServiceConnection.exists?(connection.id) || connection.reload.status != "connected" } }
  end

  sweep "PATCH /api/v1/resident/service_connections/:id/residents/:resident_id", **RESIDENT_ONLY do |side, _kind|
    connection = resident_connection(side)
    helper = Agent.create!(account: side.account, name: "#{side.name.capitalize} Helper", system_prompt: "sweep", active: true, runtime: "external")
    { path: "/api/v1/resident/service_connections/#{connection.public_id}/residents/#{helper.to_param}",
      params: { enabled: true, conversation_id: notice_room(side).to_param },
      effect: -> { connection.agent_service_accesses.effective.exists?(agent: helper) } }
  end

end
