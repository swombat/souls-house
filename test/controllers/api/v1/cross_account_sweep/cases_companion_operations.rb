# What a resident asks of a device in its account (operations on a computer,
# a phone's location and photos) and the enrollment grants that bring a
# computer in. Each finds the device, operation, request or grant through the
# calling key's own account or resident, so another account's key naming the
# owner's gets 404. Dispatch reaches the device over CompanionChannel; that
# broadcast is stubbed around every request and answers only the owner's
# device, so a denied request provably sends nothing.
module ApiV1CrossAccountSweep

  # A connected computer granting the side's resident write access.
  def self.connected_computer(side)
    request_id = "sweep-#{SecureRandom.hex(4)}"
    grant = CompanionEnrollmentGrant.create!(account: side.account, minting_agent: side.resident,
      created_by_user: side.user, name: "Sweep", device_request_id: request_id,
      policy: { "residents" => [ { "id" => side.resident.obfuscated_id,
        "volumes" => [ { "volume" => "sweep-volume", "access" => "write" } ], "execute" => false } ] },
      expires_at: 1.hour.from_now)
    device, credential = CompanionEnrollmentGrant.enroll!(grant.issue_token!(side.resident), request_id)
    device or raise "sweep: enrollment refused"
    device.update!(connection_epoch: "sweep-epoch")
    [ device, credential ]
  end

  # The device channel, stubbed: it records each broadcast and refuses one to
  # any device but this side's.
  def self.device_channel(device)
    calls = []
    answer = lambda do |target, envelope|
      raise "broadcast to another side's device" unless target.id == device.id

      calls << envelope[:request_id]
    end
    { around: ->(request) { CompanionChannel.stub(:broadcast_to, answer) { request.call } }, outbound: -> { calls } }
  end

  def self.operation(side, device, kind: "read", arguments: { "volume" => "sweep-volume", "path" => "sweep" })
    CompanionChannel.stub(:broadcast_to, nil) do
      CompanionOperation.start!(device:, agent: side.resident, kind:, arguments:).tap(&:dispatch!)
    end
  end

  sweep "POST /api/v1/companion_devices/:companion_device_id/operations", **RESIDENT_ONLY, own: :accepted do |side, _kind|
    device, _credential = connected_computer(side)
    { path: "/api/v1/companion_devices/#{device.to_param}/operations",
      params: { operation: "read", arguments: { volume: "sweep-volume", path: "sweep" } },
      **device_channel(device),
      effect: -> { CompanionOperation.where(companion_device: device, agent: side.resident, state: "dispatched").exists? } }
  end

  sweep "GET /api/v1/companion_devices/:companion_device_id/operations/:id", **RESIDENT_ONLY do |side, _kind|
    device, _credential = connected_computer(side)
    { path: "/api/v1/companion_devices/#{device.to_param}/operations/#{operation(side, device).obfuscated_id}" }
  end

  # The device has answered; the owner takes the body once.
  sweep "GET /api/v1/companion_devices/:companion_device_id/operations/:id/body", **RESIDENT_ONLY do |side, _kind|
    device, _credential = connected_computer(side)
    op = operation(side, device)
    op.complete!(epoch: "sweep-epoch", revision: device.grant_revision, data: "sweep bytes", content_type: "application/octet-stream") or
      raise "sweep: operation not completed"
    { path: "/api/v1/companion_devices/#{device.to_param}/operations/#{op.obfuscated_id}/body",
      effect: -> { op.reload.body.nil? } }
  end

  sweep "PUT /api/v1/companion_devices/:companion_device_id/operations/:id/input", **RESIDENT_ONLY, own: :created do |side, _kind|
    device, _credential = connected_computer(side)
    op = CompanionOperation.start!(device:, agent: side.resident, kind: "write",
      arguments: { "volume" => "sweep-volume", "path" => "sweep", "input_size" => 5 })
    { path: "/api/v1/companion_devices/#{device.to_param}/operations/#{op.obfuscated_id}/input",
      params: "SWEEP", as: nil, headers: { "CONTENT_TYPE" => "application/octet-stream" },
      **device_channel(device),
      effect: -> { op.reload.input.present? && op.state == "dispatched" } }
  end

  # A phone enrolled in the side's account, granting its resident `action`.
  def self.granted_phone(side, action)
    secret = "shpi_#{SecureRandom.urlsafe_base64(32)}"
    request_id = "sweep-phone-#{SecureRandom.hex(4)}"
    _grant, token = PhoneEnrollment.open!(account: side.account, user: side.user, installation_digest: PhoneEnrollment.digest(secret),
      name: "Sweep phone", request_id:, capabilities: %w[camera location])
    device = CompanionDevice.authenticate(PhoneEnrollment.redeem!(token, secret, request_id).fetch("device_credential"))
    device.update!(connection_epoch: "sweep-epoch")
    device.grant_phone_action!(agent: side.resident, action:, actor: side.user)
    device
  end

  sweep "GET /api/v1/companion_devices/:companion_device_id/phone_location", **RESIDENT_ONLY do |side, _kind|
    { path: "/api/v1/companion_devices/#{granted_phone(side, 'location').to_param}/phone_location" }
  end

  def self.photo_chat(side)
    side.account.chats.create!(model_id: "openrouter/auto", title: "Sweep photo", agents: [ side.resident ])
  end

  sweep "POST /api/v1/companion_devices/:companion_device_id/phone_photo_requests", **RESIDENT_ONLY, own: :accepted do |side, _kind|
    residents_on!
    device = granted_phone(side, "photo")
    chat = photo_chat(side)
    { path: "/api/v1/companion_devices/#{device.to_param}/phone_photo_requests",
      params: { chat_id: chat.to_param, reason: "Sweep" },
      **device_channel(device),
      effect: -> { PhonePhotoRequest.where(companion_device: device, agent: side.resident, chat:).exists? } }
  end

  sweep "GET /api/v1/companion_devices/:companion_device_id/phone_photo_requests/:id", **RESIDENT_ONLY do |side, _kind|
    residents_on!
    device = granted_phone(side, "photo")
    request_row = CompanionChannel.stub(:broadcast_to, nil) do
      PhonePhotoRequest.start!(device:, agent: side.resident, chat: photo_chat(side), reason: "Sweep",
        timeout_seconds: PhonePhotoRequest::DEFAULT_TIMEOUT)
    end
    { path: "/api/v1/companion_devices/#{device.to_param}/phone_photo_requests/#{request_row.obfuscated_id}" }
  end

  sweep "POST /api/v1/companion_enrollment_grants", keys: :human, refused: { resident: :forbidden }, own: :created do |side, _kind|
    request_id = "sweep-grant-#{SecureRandom.hex(4)}"
    { path: "/api/v1/companion_enrollment_grants",
      params: in_account(side, minting_agent_id: side.resident.to_param, name: "Sweep", device_request_id: request_id,
        expires_at: 1.hour.from_now.iso8601,
        policy: { residents: [ { id: side.resident.obfuscated_id,
          volumes: [ { volume: "sweep-volume", access: "read" } ], execute: false } ] }),
      effect: -> { CompanionEnrollmentGrant.where(account: side.account, device_request_id: request_id).exists? } }
  end

  sweep "POST /api/v1/companion_enrollment_grants/:id/token", **RESIDENT_ONLY, own: :created do |side, _kind|
    grant = CompanionEnrollmentGrant.create!(account: side.account, minting_agent: side.resident,
      created_by_user: side.user, name: "Sweep", device_request_id: "sweep-#{SecureRandom.hex(4)}",
      policy: { "residents" => [ { "id" => side.resident.obfuscated_id,
        "volumes" => [ { "volume" => "sweep-volume", "access" => "read" } ], "execute" => false } ] },
      expires_at: 1.hour.from_now)
    { path: "/api/v1/companion_enrollment_grants/#{grant.to_param}/token",
      effect: -> { grant.reload.token_digest.present? } }
  end

end
