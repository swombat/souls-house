# A resident admin (agents.account_admin) managing its home account's people,
# under /api/v1/resident/members and /api/v1/resident/invitations. Resident
# keys only (a person's key is 403), home account only: account_id naming any
# other account is 404, and a membership is found only in the home account.
module ApiV1CrossAccountSweep

  def self.resident_admin!(side)
    side.resident.update!(account_admin: true)
    side.account.update!(granted_plan: "partners")
  end

  def self.admin_notice_room(side)
    side.account.chats.create!(model_id: "openrouter/auto", title: "Sweep people #{side.name}", agents: [ side.resident ])
  end

  sweep "GET /api/v1/resident/members", **RESIDENT_ONLY do |side, _kind|
    resident_admin!(side)
    { path: "/api/v1/resident/members", params: in_account(side) }
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/resident/members/:id", **RESIDENT_ONLY do |side, _kind|
      resident_admin!(side)
      member = User.create!(email_address: "member-#{SecureRandom.hex(4)}@sweep.test", password: "sweep-password-123")
      membership = Membership.create!(account: side.account, user: member, role: :member, confirmed_at: 1.day.ago)
      { path: "/api/v1/resident/members/#{membership.to_param}",
        params: { role: "admin", conversation_id: admin_notice_room(side).to_param },
        effect: -> { membership.reload.role == "admin" } }
    end
  end

  sweep "POST /api/v1/resident/invitations", **RESIDENT_ONLY, own: :created do |side, _kind|
    resident_admin!(side)
    email = "invited-#{SecureRandom.hex(4)}@sweep.test"
    { path: "/api/v1/resident/invitations",
      params: in_account(side, email:, role: "member", conversation_id: admin_notice_room(side).to_param),
      effect: -> { side.account.memberships.joins(:user).exists?(users: { email_address: email }) } }
  end

end
