# The resident-management routes a person's key uses (Api::V1::ResidentsController):
# the catalogue and births name the account with account_id; the rest find the
# resident among the reachable ones, then take authority from its own account.
# A resident key is refused. Another account's person reaches none of the
# owner's residents, connections or births.
module ApiV1CrossAccountSweep

  # A resident of the side's own, in a given onboarding state, so the retries
  # have something to retry without disturbing side.resident.
  def self.sweep_newborn(side, **state)
    residents_on!
    side.account.agents.create!(name: "#{side.name.capitalize} Newborn", system_prompt: "sweep",
                                model_id: "openrouter/auto", birth_committed_at: Time.current, **state)
  end

  def self.sweep_github_connection(side)
    side.account.service_connections.create!(
      connected_by_user: side.user, provider: "github", external_subject_id: "github-sweep-#{side.name}-#{SecureRandom.hex(4)}",
      external_identity: side.name, label: "#{side.name}/repository", management_scope: "personal",
      credential_kind: "token", credential_fingerprint: "sweep-#{SecureRandom.hex(4)}",
      credential_payload_hash: { "token" => "github_pat_sweep" },
      credential_metadata: { "credential_strategy" => "static", "repository" => "#{side.name}/repository" }
    )
  end

  def self.sweep_whatsapp_connection(side)
    attributes = Services::Definition.fetch("whatsapp").adapter.connection_attributes(credentials: {}, user: side.user)
    side.account.service_connections.create!(
      connected_by_user: side.user, provider: "whatsapp", management_scope: "personal", status: "connected",
      label: attributes[:label], credential_kind: attributes[:credential_kind],
      credential_fingerprint: attributes[:credential_fingerprint], credential_metadata: attributes[:credential_metadata],
      credential_payload_hash: attributes[:credential_payload]
    )
  end

  sweep "GET /api/v1/residents/catalogue", **HUMAN_ONLY do |side, _kind|
    residents_on!
    { path: "/api/v1/residents/catalogue", params: in_account(side) }
  end

  sweep "POST /api/v1/residents", **HUMAN_ONLY, own: :created do |side, _kind|
    residents_on!
    name = "Born #{side.name}"
    { path: "/api/v1/residents",
      params: in_account(side, agent: { name:, system_prompt: "You are helpful", model_id: "openrouter/auto" }),
      effect: -> { side.account.agents.exists?(name:) } }
  end

  sweep "POST /api/v1/residents/:id/provisioning_retry", **HUMAN_ONLY, own: :accepted do |side, _kind|
    agent = sweep_newborn(side, runtime: "provisioning", sandbox_last_error: "boom", sandbox_last_error_at: Time.current)
    { path: "/api/v1/residents/#{agent.to_param}/provisioning_retry", effect: -> { agent.reload.sandbox_last_error.nil? } }
  end

  sweep "POST /api/v1/residents/:id/orientation_retry", **HUMAN_ONLY, own: :accepted do |side, _kind|
    agent = sweep_newborn(side, runtime: "external", health_state: "healthy", uuid: SecureRandom.uuid_v7,
                                orientation_last_error: "timeout", orientation_last_error_at: Time.current)
    { path: "/api/v1/residents/#{agent.to_param}/orientation_retry", effect: -> { agent.reload.orientation_last_error.nil? } }
  end

  sweep "PATCH /api/v1/residents/:id/service_accesses/:connection_id", **HUMAN_ONLY do |side, _kind|
    residents_on!
    connection = sweep_github_connection(side)
    { path: "/api/v1/residents/#{side.resident.to_param}/service_accesses/#{connection.public_id}", params: { enabled: true },
      effect: -> { side.resident.agent_service_accesses.enabled.exists?(service_connection: connection) } }
  end

  sweep "PATCH /api/v1/residents/:id/service_accesses/:connection_id/send_grant", **HUMAN_ONLY do |side, _kind|
    residents_on!
    connection = sweep_whatsapp_connection(side)
    access = side.resident.agent_service_accesses.create!(service_connection: connection, enabled: true)
    { path: "/api/v1/residents/#{side.resident.to_param}/service_accesses/#{connection.public_id}/send_grant",
      params: { can_send: true }, effect: -> { access.reload.can_send? } }
  end

end
