require "minitest/mock"
require "support/comms_send_helpers"

# Writes through a service connection: a comms send (WhatsApp) and Postiz
# (channels, drafts, posts, uploads). Like the reads, each finds the
# connection through the calling resident's effective access, so only
# resident keys use them (a person's key gets 403) and another account's
# resident finds nothing. The outbound side is stubbed around every request
# on the target, and each stub answers only its own side's connection, so a
# gate that let the outsider through would reach it and answer like the owner.
module ApiV1CrossAccountSweep

  CommsSendSweep = Object.new.extend(CommsSendHelpers)

  # A WhatsApp connection the side's own person owns, one chat, and the
  # resident's access with sending granted.
  def self.sweep_whatsapp_sender(side)
    connection = CommsSendSweep.build_whatsapp_connection(side.account, side.user)
    access = side.resident.agent_service_accesses.create!(service_connection: connection, enabled: true)
    access.change_send_grant!(true, actor: side.user)
    chat = connection.comms_chats.create!(provider_chat_id: "447700900123@s.whatsapp.net", name: "Sweep", kind: "direct")
    [ connection, chat ]
  end

  sweep "POST /api/v1/service_connections/:service_connection_id/comms/messages", **SC_RESIDENT_ONLY, own: :created do |side, _kind|
    connection, chat = sweep_whatsapp_sender(side)
    calls = []
    answer = lambda do |send|
      calls << send.id
      raise "the connector was asked to send through another side's connection" unless send.service_connection_id == connection.id

      CommsSendSweep.sent_outcome(send)
    end
    { path: "/api/v1/service_connections/#{connection.public_id}/comms/messages",
      params: { chat: chat.provider_chat_id, text: "Swept send", client_request_id: "sweep-#{SecureRandom.hex(4)}" },
      around: ->(request) { CommsConnector.stub(:send_text, answer) { request.call } }, outbound: -> { calls },
      effect: -> { CommsSend.where(service_connection: connection, comms_chat: chat, status: "sent").exists? } }
  end

  def self.sweep_postiz(side)
    grant(side, side.account.service_connections.create!(
      connected_by_user: side.user, provider: "postiz", management_scope: "personal",
      credential_kind: "token", status: "connected",
      credential_payload_hash: { "api_token" => "postiz-sweep-#{SecureRandom.hex(4)}", "api_base" => Services::PostizAdapter::DEFAULT_BASE },
      credential_metadata: { "credential_strategy" => "postiz_proxy" }
    ))
  end

  # A stand-in adapter that answers only this side's connection and records
  # each call it answered.
  def self.postiz_adapter(connection, calls)
    adapter = Object.new
    check = lambda do |given, operation|
      calls << operation
      raise "Postiz was called with another side's connection" unless given.id == connection.id

      true
    end
    adapter.define_singleton_method(:list_channels) { |given| check.(given, :channels) && [ { id: "c1" } ] }
    adapter.define_singleton_method(:create_draft) { |given, **| check.(given, :draft) && [ { id: "draft1" } ] }
    adapter.define_singleton_method(:create_post) { |given, **| check.(given, :post) && [ { id: "post1" } ] }
    adapter.define_singleton_method(:upload_media) { |given, file:| check.(given, :upload) && { id: "media1", path: file.original_filename } }
    adapter
  end

  def self.postiz_target(side, segment, operation, params: {}, as: :json)
    connection = sweep_postiz(side)
    calls = []
    adapter = postiz_adapter(connection, calls)
    target = { path: "/api/v1/service_connections/#{connection.public_id}/postiz/#{segment}", params:,
      around: ->(request) { Services::Definition.fetch("postiz").stub(:adapter, adapter) { request.call } },
      outbound: -> { calls } }
    target[:as] = as unless as == :json
    # A GET has no effect to name; a write's is the call it made.
    operation == :channels ? target : target.merge(effect: -> { calls.include?(operation) })
  end

  sweep "GET /api/v1/service_connections/:service_connection_id/postiz/channels", **SC_RESIDENT_ONLY do |side, _kind|
    postiz_target(side, "channels", :channels)
  end

  sweep "POST /api/v1/service_connections/:service_connection_id/postiz/drafts", **SC_RESIDENT_ONLY do |side, _kind|
    postiz_target(side, "drafts", :draft, params: { channel_id: "c1", content: "Swept draft" })
  end

  sweep "POST /api/v1/service_connections/:service_connection_id/postiz/posts", **SC_RESIDENT_ONLY do |side, _kind|
    postiz_target(side, "posts", :post, params: { channel_id: "c1", content: "Swept post", mode: "draft" })
  end

  # Multipart: the request carries the file.
  sweep "POST /api/v1/service_connections/:service_connection_id/postiz/uploads", **SC_RESIDENT_ONLY do |side, _kind|
    postiz_target(side, "uploads", :upload, params: { file: sweep_upload }, as: nil)
  end

end
