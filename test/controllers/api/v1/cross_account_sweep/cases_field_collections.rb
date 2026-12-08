require "digest"

# Field routes with no id: lists, creates and account-wide settings. The
# account is the one the key names in account_id, so another account's key
# naming the owner's account must get 404 (ApiHomeAccountOnly, or
# requested_account for the routes that only take a person), never a quiet
# answer about its own account.
module ApiV1CrossAccountSweep

  def self.in_account(side, params = {}) = { account_id: side.account.to_param }.merge(params)

  def self.field_list(route)
    sweep "GET #{route}" do |side, _kind|
      residents_on!
      { path: route, params: in_account(side) }
    end
  end

  %w[/api/v1/field/files /api/v1/field/recordings /api/v1/field/songs /api/v1/field/tags
    /api/v1/field/tweet_stream /api/v1/field/tweets /api/v1/field/voices /api/v1/field_tables].each { |route| field_list(route) }

  sweep "GET /api/v1/field/limits", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    residents_on!
    { path: "/api/v1/field/limits", params: in_account(side) }
  end

  sweep "GET /api/v1/field/search" do |side, _kind|
    residents_on!
    { path: "/api/v1/field/search", params: in_account(side, query: "sweep") }
  end

  sweep "GET /api/v1/field/voices/resolve" do |side, _kind|
    sweep_voice(side)
    { path: "/api/v1/field/voices/resolve", params: in_account(side, name: "Sweep Voice") }
  end

  # Multipart: the request carries the file.
  sweep "POST /api/v1/field/files", own: :created do |side, _kind|
    residents_on!
    { path: "/api/v1/field/files", as: nil, params: in_account(side, file: sweep_upload, title: "Swept file"),
      effect: -> { side.account.field_files.kept.exists?(title: "Swept file") } }
  end

  sweep "POST /api/v1/field/songs", own: :created do |side, _kind|
    residents_on!
    { path: "/api/v1/field/songs", params: in_account(side, title: "Swept song", links: [ "https://youtu.be/y8AWFf7EAc4" ]),
      effect: -> { side.account.field_songs.kept.exists?(title: "Swept song") } }
  end

  sweep "POST /api/v1/field_tables", own: :created do |side, _kind|
    residents_on!
    { path: "/api/v1/field_tables", params: in_account(side, name: "Swept table", columns: [ { key: "name" } ]),
      effect: -> { side.account.field_tables.kept.exists?(name: "Swept table") } }
  end

  # Recording creation, its direct upload, the "is one of these you?" hint,
  # voices and account-wide voice settings are a person's (require_human_actor!).
  sweep "POST /api/v1/field/recordings", keys: :human, own: :created, refused: { resident: :forbidden } do |side, _kind|
    residents_on!
    blob = RecordingMaker.new.pinned_blob(account: side.account, user: side.user)
    { path: "/api/v1/field/recordings", params: in_account(side, upload_id: blob.signed_id, title: "Swept recording"),
      effect: -> { side.account.field_recordings.exists?(title: "Swept recording") } }
  end

  sweep "POST /api/v1/field/recordings/uploads", keys: :human, own: :created, refused: { resident: :forbidden } do |side, _kind|
    residents_on!
    filename = "sweep-#{SecureRandom.hex(4)}.webm"
    { path: "/api/v1/field/recordings/uploads",
      params: in_account(side, blob: { filename:, content_type: "audio/webm", byte_size: 100_000,
        checksum: Digest::MD5.base64digest("sweep") }),
      effect: -> { ActiveStorage::Blob.exists?(filename:) } }
  end

  sweep "POST /api/v1/field/recordings/dismiss_you_hint", keys: :human, own: :no_content, refused: { resident: :forbidden } do |side, _kind|
    residents_on!
    { path: "/api/v1/field/recordings/dismiss_you_hint", params: in_account(side),
      effect: -> { side.user.reload.field_you_hint_dismissed_at.present? } }
  end

  sweep "POST /api/v1/field/voices", keys: :human, own: :created, refused: { resident: :forbidden } do |side, _kind|
    residents_on!
    { path: "/api/v1/field/voices", params: in_account(side, name: "Swept Voice"),
      effect: -> { side.account.field_voices.kept.exists?(name: "Swept Voice") } }
  end

  # Starts from a stored print and sample, so the effect is that both went.
  sweep "DELETE /api/v1/field/voices/prints", keys: :human, own: :no_content, refused: { resident: :forbidden } do |side, _kind|
    sample = sweep_sample(side)
    voice = sample.field_voice
    print = FieldVoiceprint.create!(account: side.account, field_voice: voice, generation: voice.print_generation,
      print: "sweep-not-a-biometric-print", profile: "ecapa-sweep", sample_digest: "sweep",
      sample_count: 1, recording_count: 0, speech_ms: 4_000)
    { path: "/api/v1/field/voices/prints", params: in_account(side),
      effect: -> { !FieldVoiceprint.exists?(print.id) && !FieldVoiceSample.exists?(sample.id) } }
  end

  sweep "PATCH /api/v1/field/voices/recognition", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    residents_on!
    side.account.update!(recognise_voices: false)
    { path: "/api/v1/field/voices/recognition", params: in_account(side, recognise_voices: true),
      effect: -> { side.account.reload.recognise_voices } }
  end

end
