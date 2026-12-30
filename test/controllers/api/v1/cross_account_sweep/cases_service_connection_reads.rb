require "minitest/mock"
require "support/telegram_comms_helpers"

# Reads through a service connection: the refresh-broker token, the read proxy
# (Monzo), the Google relay, and the comms reads (Telegram). Each finds the connection through
# the calling resident's effective AgentServiceAccess, so only resident keys
# use them (a person's key gets 403) and another account's resident finds
# nothing. Sends and Postiz posting are not here.
module ApiV1CrossAccountSweep

  # A resident's enabled access to a connection in its own account.
  def self.grant(side, connection)
    side.resident.agent_service_accesses.create!(service_connection: connection, enabled: true)
    connection
  end

  def self.sweep_oauth_connection(side, provider:, strategy:, access_token:)
    grant(side, side.account.service_connections.create!(
      connected_by_user: side.user, provider:, external_subject_id: "#{provider}-#{SecureRandom.hex(4)}",
      management_scope: "personal", credential_kind: "oauth2",
      credential_payload_hash: { "access_token" => access_token, "refresh_token" => "sweep-refresh",
                                 "expires_at" => 2.days.from_now.utc.iso8601 },
      credential_metadata: { "credential_strategy" => strategy }
    ))
  end

  # A Monzo read-proxy connection whose provider answers only this side's
  # token, so the owner's 200 means the owner's connection was read.
  def self.sweep_monzo(side)
    token = "monzo-sweep-#{SecureRandom.hex(6)}"
    WebMock::API.stub_request(:get, "https://api.monzo.com/accounts")
      .with(headers: { "Authorization" => "Bearer #{token}" })
      .to_return(status: 200, body: { accounts: [] }.to_json)
    sweep_oauth_connection(side, provider: "monzo", strategy: "read_proxy", access_token: token)
  end

  def self.sweep_telegram(side)
    connection = grant(side, TelegramSweep.telegram_connection(account: side.account, user: side.user))
    connection.comms_chats.create!(provider_chat_id: "user:1", kind: "direct", sync_state: { "synced" => true })
    connection
  end

  # TelegramCommsHelpers' setup and fake connector, outside a test instance.
  TelegramSweep = Object.new.extend(TelegramCommsHelpers)

  SC_RESIDENT_ONLY = { keys: :resident, refused: { human: :forbidden } }.freeze

  sweep "GET /api/v1/service_connections/:service_connection_id/access_token", **SC_RESIDENT_ONLY do |side, _kind|
    connection = sweep_oauth_connection(side, provider: "oura", strategy: "refresh_broker", access_token: "oura-sweep")
    { path: "/api/v1/service_connections/#{connection.public_id}/access_token" }
  end

  # The Google relay (#1470): Google answers only this side's token, so the
  # effect is a call that left the house carrying the owner's own credential.
  sweep "POST /api/v1/service_connections/:service_connection_id/google_request", **SC_RESIDENT_ONLY do |side, _kind|
    token = "google-sweep-#{SecureRandom.hex(6)}"
    url = "https://www.googleapis.com/drive/v3/files"
    sent = { headers: { "Authorization" => "Bearer #{token}" } }
    WebMock::API.stub_request(:post, url).with(**sent).to_return(status: 200, body: "{}")
    connection = sweep_oauth_connection(side, provider: "google_workspace", strategy: "refresh_broker", access_token: token)
    { path: "/api/v1/service_connections/#{connection.public_id}/google_request", params: "{}", as: nil,
      headers: { "CONTENT_TYPE" => "application/octet-stream", "X-Google-Method" => "POST", "X-Google-Url" => url,
                 "X-Google-Content-Type" => "application/json" },
      effect: -> { WebMock::RequestRegistry.instance.times_executed(WebMock::RequestPattern.new(:post, url, **sent)).positive? } }
  end

  sweep "GET /api/v1/service_connections/:service_connection_id/read/*path", **SC_RESIDENT_ONLY do |side, _kind|
    { path: "/api/v1/service_connections/#{sweep_monzo(side).public_id}/read/accounts" }
  end

  # The bare root names no readable path, so even the owner's resident is
  # refused, but only after its connection is found: 403 there, 404 outside.
  sweep "GET /api/v1/service_connections/:service_connection_id/read", **SC_RESIDENT_ONLY, own: :forbidden do |side, _kind|
    { path: "/api/v1/service_connections/#{sweep_monzo(side).public_id}/read" }
  end

  sweep "GET /api/v1/service_connections/:service_connection_id/comms/chats", **SC_RESIDENT_ONLY do |side, _kind|
    { path: "/api/v1/service_connections/#{sweep_telegram(side).public_id}/comms/chats" }
  end

  sweep "GET /api/v1/service_connections/:service_connection_id/comms/messages", **SC_RESIDENT_ONLY do |side, _kind|
    { path: "/api/v1/service_connections/#{sweep_telegram(side).public_id}/comms/messages", params: { chat: "user:1" } }
  end

  sweep "GET /api/v1/service_connections/:service_connection_id/comms/search", **SC_RESIDENT_ONLY do |side, _kind|
    connection = sweep_telegram(side)
    calls = []
    { path: "/api/v1/service_connections/#{connection.public_id}/comms/search", params: { query: "lunch" },
      around: lambda { |request|
        TelegramSweep.with_telegram_connector(replies: { "search" => { results: [] } }) do |requests|
          request.call
          calls.concat(requests)
        end
      },
      outbound: -> { calls } }
  end

end
