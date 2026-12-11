# The account's administration under /api/v1/account: its page, model keys,
# access keys, costs, guests, invitations, leaving, notices, service
# connections, subscription allowances and visual tags. Person keys only
# (ApiHumanActor turns a resident key away with 403). Account-level routes act
# in the account account_id names, which another account's person must not
# reach; a route on one record finds it through administrable_accounts, the
# key's own account. Also the practices a key edits by id.
module ApiV1CrossAccountSweep

  PERSON_ONLY = { keys: :human, refused: { resident: :forbidden } }.freeze

  def self.account_read(route, **options)
    sweep "GET #{route}", **PERSON_ONLY, **options do |side, _kind|
      residents_on!
      { path: route, params: in_account(side) }
    end
  end

  account_read "/api/v1/account"
  account_read "/api/v1/account/ai_provider_keys"
  account_read "/api/v1/account/api_keys"
  account_read "/api/v1/account/costs"
  account_read "/api/v1/account/guest_memberships"
  account_read "/api/v1/account/notices"
  account_read "/api/v1/account/service_connections"
  account_read "/api/v1/account/service_connections/providers"
  account_read "/api/v1/account/subscription_usage"

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/account", **PERSON_ONLY do |side, _kind|
      name = "Swept #{verb} #{SecureRandom.hex(3)}"
      { path: "/api/v1/account", params: in_account(side, name:),
        effect: -> { side.account.reload.name == name } }
    end

    sweep "#{verb} /api/v1/account/ai_provider_keys", **PERSON_ONLY do |side, _kind|
      { path: "/api/v1/account/ai_provider_keys", params: in_account(side, anthropic_api_key: "sk-ant-sweep-#{verb}"),
        effect: -> { side.account.reload.ai_api_keys_configured.values_at(:anthropic, "anthropic").any? } }
    end
  end

  # A resident in a second account the owner also belongs to: the one
  # GuestMembership.candidates_for offers. The outsider belongs to neither.
  def self.guest_candidate(side)
    residents_on!
    home = Account.create!(name: "Sweep #{side.name} other home", account_type: :team)
    Membership.create!(account: home, user: side.user, role: :owner, confirmed_at: 1.day.ago)
    Agent.create!(account: home, name: "#{side.name.capitalize} Visitor", system_prompt: "sweep", active: true, runtime: "external")
  end

  sweep "POST /api/v1/account/guest_memberships", **PERSON_ONLY, own: :created do |side, _kind|
    agent = guest_candidate(side)
    { path: "/api/v1/account/guest_memberships", params: in_account(side, agent_id: agent.to_param),
      effect: -> { side.account.guest_memberships.exists?(agent:) } }
  end

  # A second member needs a plan for more than one person.
  sweep "POST /api/v1/account/invitations", **PERSON_ONLY, own: :created do |side, _kind|
    side.account.update!(granted_plan: "partners")
    email = "invitee-#{SecureRandom.hex(4)}@sweep.test"
    { path: "/api/v1/account/invitations", params: in_account(side, email:, role: "member"),
      effect: -> { side.account.memberships.joins(:user).exists?(users: { email_address: email }) } }
  end

  sweep "POST /api/v1/account/invitations/:id/resend", **PERSON_ONLY do |side, _kind|
    side.account.update!(granted_plan: "partners")
    invitation = side.account.send_invitation(email: "pending-#{SecureRandom.hex(4)}@sweep.test", role: "member", invited_by: side.user)
    invitation.update_columns(invited_at: 2.days.ago)
    { path: "/api/v1/account/invitations/#{invitation.to_param}/resend",
      effect: -> { invitation.reload.invited_at > 1.hour.ago } }
  end

  # Leaving needs another owner to stay behind.
  sweep "DELETE /api/v1/account/membership", **PERSON_ONLY do |side, _kind|
    side.account.update!(granted_plan: "partners")
    other = User.create!(email_address: "co-owner-#{SecureRandom.hex(4)}@sweep.test", password: "sweep-password-123")
    Membership.create!(account: side.account, user: other, role: :owner, confirmed_at: 1.day.ago)
    { path: "/api/v1/account/membership", params: in_account(side),
      effect: -> { !side.account.memberships.exists?(user: side.user) } }
  end

  sweep "POST /api/v1/account/notices", **PERSON_ONLY, own: :created do |side, kind|
    residents_on!
    body = "Swept notice #{kind} #{SecureRandom.hex(3)}"
    { path: "/api/v1/account/notices", params: in_account(side, body:, expires_in_days: Notice::EXPIRY_DAYS.first),
      effect: -> { side.account.notices.exists?(body:) } }
  end

  sweep "DELETE /api/v1/account/notices/:id", **PERSON_ONLY do |side, _kind|
    residents_on!
    notice = Notice.announce_to_account!(account: side.account, body: "Swept notice to end",
      expires_in_days: Notice::EXPIRY_DAYS.first, created_by: side.user)
    { path: "/api/v1/account/notices/#{notice.to_param}",
      effect: -> { !Notice.active.exists?(notice.id) } }
  end

  # Porkbun answers only this side's key, so the owner's 201 means the
  # owner's credentials were checked; the outsider must call nobody.
  sweep "POST /api/v1/account/service_connections", **PERSON_ONLY, own: :created do |side, _kind|
    api_key = "pk1_sweep_#{SecureRandom.hex(4)}"
    %w[/ping /domain/listAll].each do |endpoint|
      body = endpoint == "/ping" ? { status: "SUCCESS", account: side.name, scopes: [ "dns" ], credentialsValid: true } : { status: "SUCCESS", domains: [] }
      WebMock::API.stub_request(:post, "https://api.porkbun.com/api/json/v3#{endpoint}")
        .with(body: WebMock::API.hash_including(apikey: api_key))
        .to_return(status: 200, body: body.to_json, headers: { "Content-Type" => "application/json" })
    end
    { path: "/api/v1/account/service_connections",
      params: in_account(side, provider: "porkbun", credentials: { api_key:, secret_key: "sk1_sweep" }),
      effect: -> { side.account.service_connections.exists?(provider: "porkbun") } }
  end

  def self.static_connection(side)
    side.account.service_connections.create!(
      connected_by_user: side.user, provider: "github", external_subject_id: "github-sweep-#{SecureRandom.hex(4)}",
      external_identity: side.name, label: "Sweep", management_scope: "personal", credential_kind: "token",
      credential_fingerprint: "sweep-#{SecureRandom.hex(4)}", credential_payload_hash: { "token" => "github_pat_sweep" },
      credential_metadata: { "credential_strategy" => "static", "repository" => "sweep/repository" }
    )
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/account/service_connections/:id", **PERSON_ONLY do |side, _kind|
      connection = static_connection(side)
      label = "Relabelled #{verb}"
      { path: "/api/v1/account/service_connections/#{connection.public_id}", params: { label: },
        effect: -> { connection.reload.label == label } }
    end
  end

  sweep "DELETE /api/v1/account/service_connections/:id", **PERSON_ONLY do |side, _kind|
    connection = static_connection(side)
    { path: "/api/v1/account/service_connections/#{connection.public_id}",
      effect: -> { !ServiceConnection.exists?(connection.id) || connection.reload.credential_payload_hash.blank? } }
  end

  sweep "POST /api/v1/account/visual_tags", **PERSON_ONLY, own: :created do |side, kind|
    label = "Swept tag #{kind}"
    { path: "/api/v1/account/visual_tags", params: in_account(side, label:, icon: "Check", colour: "teal"),
      effect: -> { side.account.visual_tags.exists?(label:) } }
  end

  def self.account_tag(side) = side.account.visual_tags.create!(label: "Sweep tag #{SecureRandom.hex(3)}", icon: "Check", colour: "teal")

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/account/visual_tags/:id", **PERSON_ONLY do |side, _kind|
      tag = account_tag(side)
      label = "Renamed #{verb}"
      { path: "/api/v1/account/visual_tags/#{tag.to_param}", params: { label: },
        effect: -> { tag.reload.label == label } }
    end
  end

  sweep "DELETE /api/v1/account/visual_tags/:id", **PERSON_ONLY do |side, _kind|
    tag = account_tag(side)
    { path: "/api/v1/account/visual_tags/#{tag.to_param}",
      effect: -> { !VisualTag.exists?(tag.id) } }
  end

  # Practices by id: a person or the home resident; a key reaches only its
  # own account's practices.
  def self.account_practice(side, text) = AccountPractice.add!(account: side.account, text:, by: side.user)

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/account_practices/:id" do |side, kind|
      residents_on!
      practice = account_practice(side, "Practice #{verb} #{kind}")
      text = "Revised #{verb} #{kind}"
      { path: "/api/v1/account_practices/#{practice.to_param}", params: { text: },
        effect: -> { practice.reload.text == text } }
    end
  end

  sweep "DELETE /api/v1/account_practices/:id" do |side, kind|
    residents_on!
    practice = account_practice(side, "Practice to drop #{kind}")
    { path: "/api/v1/account_practices/#{practice.to_param}",
      effect: -> { !side.account.account_practices.exists?(practice.id) } }
  end

end
