# The calling person's own profile, settings and avatar (/api/v1/me). Each
# acts on the credential's person, never on one a request names. A key
# naming another account's account_id is 404 (ApiV1SelfEndpoints scopes it
# to the key's own account), so the named request runs through the same
# no-trace check as any refusal.
module ApiV1CrossAccountSweep

  ME_SELF = { key: :human, refused: { resident: :forbidden }, named: :not_found }.freeze

  # A complete profile (settings validate both names), named per side.
  def self.sweep_profile(side)
    profile = side.user.profile || side.user.build_profile
    profile.update!(first_name: "Seeded #{side.name}", last_name: "Sweep")
    profile
  end

  def self.sweep_avatar_upload = Rack::Test::UploadedFile.new(AVATAR_PNG, "image/png")

  sweep_self "GET /api/v1/me", **ME_SELF do |side|
    { path: "/api/v1/me", seen: side.user.email_address, read: ->(body) { body.dig("user", "email_address") } }
  end

  %w[PATCH PUT].each do |verb|
    sweep_self "#{verb} /api/v1/me", **ME_SELF do |side|
      profile = sweep_profile(side)
      { path: "/api/v1/me", params: { first_name: "Swept #{side.name}" },
        state: -> { profile.reload.first_name }, effect: -> { profile.reload.first_name == "Swept #{side.name}" } }
    end

    sweep_self "#{verb} /api/v1/me/avatar", **ME_SELF do |side|
      profile = sweep_profile(side)
      profile.retire_avatar! if profile.avatar.attached?
      { path: "/api/v1/me/avatar", as: nil, params: { avatar: sweep_avatar_upload },
        state: -> { profile.reload.avatar.attachment&.blob_id }, effect: -> { profile.reload.avatar.attached? } }
    end
  end

  sweep_self "DELETE /api/v1/me/avatar", **ME_SELF do |side|
    profile = sweep_profile(side)
    profile.avatar.attach(io: File.open(AVATAR_PNG), filename: "#{side.name}.png", content_type: "image/png")
    { path: "/api/v1/me/avatar",
      state: -> { profile.reload.avatar.attachment&.blob_id }, effect: -> { !profile.reload.avatar.attached? } }
  end

end
