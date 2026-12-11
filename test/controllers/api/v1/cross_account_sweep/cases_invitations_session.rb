# The credential itself (/api/v1/session) and accepting an invitation
# addressed to the acting person. GET /api/v1/invitations stays in
# NOT_SWEPT: with an API key its pending list is empty for every caller
# (see accepted_invitation), so a self-case can't tell two sides apart.
module ApiV1CrossAccountSweep

  # An API key reaches only invitations into its own account, and a key
  # whose person is not a confirmed member there is 404 before any action
  # (require_active_account_api_key!). So the one invitation a person key can
  # name is the accepted one that made its person a member: accepting it
  # again is 200 and changes nothing. What is swept is the lookup.
  def self.accepted_invitation(side)
    inviter = User.create!(email_address: "inviter-#{side.name}-#{SecureRandom.hex(4)}@sweep.test", password: "sweep-password-123")
    membership = side.account.memberships.find_by!(user: side.user)
    membership.update_columns(invited_by_id: inviter.id)
    membership
  end

  sweep "POST /api/v1/invitations/:id/accept", **HUMAN_ONLY do |side, _kind|
    invitation = accepted_invitation(side)
    confirmed_at = invitation.confirmed_at
    { path: "/api/v1/invitations/#{invitation.to_param}/accept",
      # Idempotent: still accepted, at the same moment as before.
      effect: -> { invitation.reload.confirmed_at == confirmed_at } }
  end

  # Whoever asks is told about themselves. Naming another account answers
  # 200 with the caller's own actor and credential, never the named one's.
  sweep "GET /api/v1/session", outsider: :ok do |side, kind|
    actor = kind == :resident ? side.resident : side.user
    { path: "/api/v1/session", params: in_account(side), own_id: actor.to_param, account_id: side.account.to_param,
      outsider_body: {
        actor: ->(shown, outsiders_own) { shown["id"] == outsiders_own.fetch(:own_id) },
        credential: ->(shown, outsiders_own) { shown["account_id"] == outsiders_own.fetch(:account_id) }
      } }
  end

  # A person's key signs itself out by deleting itself; a resident key may
  # not. Each request gets a fresh key (the side's key is replaced), since a
  # successful one leaves the caller without the key it used.
  sweep_self "DELETE /api/v1/session", key: :human, refused: { resident: :forbidden }, own: :no_content do |side|
    side.human_key = ApiKey.generate_for(side.user, name: "sweep #{side.name} #{SecureRandom.hex(3)}", account: side.account)
    key = side.human_key
    { path: "/api/v1/session", state: -> { ApiKey.where(user: side.user).pluck(:id).sort },
      effect: -> { !ApiKey.exists?(key.id) } }
  end

end
