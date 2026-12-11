# A person's device streams and the readers' view of them. Managing goes
# through /device_streams (a person's key only; the stream is found among
# the caller's own, in the account account_id names). Reading goes through
# /streams/:stream_key, found in the key's own account and only if the
# caller is the subject or a named reader. Another account's key reaches
# neither, whatever stream_key or account_id it sends.
module ApiV1CrossAccountSweep

  # The owner's stream, enabled, with its own resident as a reader and one
  # session holding one batch, so every read has something of its own.
  def self.sweep_live_stream(side)
    stream = DeviceStream.create!(account: side.account, subject_user: side.user, name: "Sweep #{side.name}",
      enabled: true, reader_agent_ids: [ side.resident.id ])
    session = stream.device_stream_sessions.create!(session_uuid: SecureRandom.uuid)
    session.device_stream_batches.create!(sequence: 1, observed_at: 1.minute.ago, rr_ms: [ 800 ], payload_digest: "sweep")
    [ stream, session ]
  end

  sweep "GET /api/v1/device_streams", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    sweep_live_stream(side)
    { path: "/api/v1/device_streams", params: in_account(side) }
  end

  sweep "POST /api/v1/device_streams", keys: :human, refused: { resident: :forbidden }, own: :created do |side, _kind|
    name = "Swept stream #{side.name}"
    { path: "/api/v1/device_streams", params: in_account(side, name:),
      effect: -> { DeviceStream.exists?(account: side.account, subject_user: side.user, name:) } }
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/device_streams/:id", keys: :human, refused: { resident: :forbidden } do |side, _kind|
      stream, = sweep_live_stream(side)
      { path: "/api/v1/device_streams/#{stream.stream_key}", params: { enabled: false },
        effect: -> { !stream.reload.enabled? } }
    end
  end

  sweep "POST /api/v1/device_streams/:id/credential", keys: :human, refused: { resident: :forbidden }, own: :created do |side, _kind|
    stream, = sweep_live_stream(side)
    { path: "/api/v1/device_streams/#{stream.stream_key}/credential",
      effect: -> { stream.device_stream_credentials.exists? } }
  end

  sweep "DELETE /api/v1/device_streams/:id/credentials/:credential_id", keys: :human, refused: { resident: :forbidden }, own: :no_content do |side, _kind|
    stream, = sweep_live_stream(side)
    stream.issue_credential!
    credential = stream.device_stream_credentials.last
    { path: "/api/v1/device_streams/#{stream.stream_key}/credentials/#{credential.to_param}",
      effect: -> { credential.reload.revoked_at.present? } }
  end

  sweep "DELETE /api/v1/device_streams/:id/sessions/:session_id", keys: :human, refused: { resident: :forbidden }, own: :no_content do |side, _kind|
    stream, session = sweep_live_stream(side)
    { path: "/api/v1/device_streams/#{stream.stream_key}/sessions/#{session.session_uuid}",
      effect: -> { session.reload.erased_at.present? } }
  end

  sweep "GET /api/v1/streams/:stream_key/latest" do |side, _kind|
    stream, = sweep_live_stream(side)
    { path: "/api/v1/streams/#{stream.stream_key}/latest" }
  end

  sweep "GET /api/v1/streams/:stream_key/sessions" do |side, _kind|
    stream, = sweep_live_stream(side)
    { path: "/api/v1/streams/#{stream.stream_key}/sessions" }
  end

  sweep "GET /api/v1/streams/:stream_key/sessions/:session_id" do |side, _kind|
    stream, session = sweep_live_stream(side)
    { path: "/api/v1/streams/#{stream.stream_key}/sessions/#{session.session_uuid}" }
  end

end
