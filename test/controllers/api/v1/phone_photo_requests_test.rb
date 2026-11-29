require "test_helper"

class Api::V1::PhonePhotoRequestsTest < ActionDispatch::IntegrationTest

  setup do
    @account = accounts(:team_account)
    @owner = users(:user_1)
    @agent = Agent.create!(account: @account, name: "Mira Photo", system_prompt: "test", active: true, runtime: "external")
    @other_agent = Agent.create!(account: @account, name: "Other Resident", system_prompt: "test", active: true, runtime: "external")
    @agent_key = ApiKey.generate_for(@owner, name: "Mira Key", agent: @agent)
    @other_key = ApiKey.generate_for(@owner, name: "Other Key", agent: @other_agent)
    @chat = Chat.create!(account: @account, title: "Photo Room")
    @chat.agents << @agent
    @chat.agents << @other_agent

    @secret = "shpi_#{SecureRandom.urlsafe_base64(32)}"
    @digest = PhoneEnrollment.digest(@secret)
    _grant, token = PhoneEnrollment.open!(account: @account, user: @owner, installation_digest: @digest,
      name: "Daniel's iPhone", request_id: "phone-1")
    @credential = PhoneEnrollment.redeem!(token, @secret, "phone-1").fetch("device_credential")
    @device = CompanionDevice.authenticate(@credential)
    @device.update!(connection_epoch: "fg-epoch")
  end

  test "owner grants on Devices, resident discovers and requests, phone acks and sends photo" do
    sign_in @owner
    patch account_companion_device_path(@account, @device),
      params: { control: "phone_grant", grant_action: "add", action_name: "photo",
        resident_id: @agent.to_param, chat_id: @chat.to_param }
    assert_redirected_to account_companion_devices_path(@account)

    # Resident sees only its own granted phone; another resident sees none.
    get "/api/v1/companion_devices", headers: bearer(@agent_key.raw_token)
    assert_response :success
    phones = response.parsed_body.fetch("phones")
    assert_equal [ @device.to_param ], phones.map { |p| p["id"] }
    assert_equal [ { "action" => "photo", "chat_id" => @chat.to_param } ], phones.first["grants"]

    get "/api/v1/companion_devices", headers: bearer(@other_key.raw_token)
    assert_response :success
    assert_equal [], response.parsed_body.fetch("phones")

    # Resident requests a photo in the granted conversation.
    post "/api/v1/companion_devices/#{@device.to_param}/phone_photo_requests",
      params: { chat_id: @chat.to_param, reason: "Can you show the circuit?" },
      headers: bearer(@agent_key.raw_token), as: :json
    assert_response :accepted
    req_id = response.parsed_body.fetch("id")
    assert_equal "pending", response.parsed_body["state"]

    # Phone acknowledges showing the prompt.
    post "/api/v1/companion/phone/photo_requests/#{req_id}/ack", headers: bearer(@credential)
    assert_response :ok
    assert_equal "shown", response.parsed_body["state"]

    get "/api/v1/companion_devices/#{@device.to_param}/phone_photo_requests/#{req_id}",
      headers: bearer(@agent_key.raw_token)
    assert_response :success
    assert_equal "shown", response.parsed_body["state"]
    assert response.parsed_body["shown_at"].present?

    # Spoofed non-image upload is refused by magic-byte sniffing.
    post "/api/v1/companion/phone/photo_requests/#{req_id}/photo",
      params: { file: fixture_file_upload("test.txt", "image/jpeg") },
      headers: bearer(@credential)
    assert_response :unsupported_media_type
    assert_equal "unsupported_type", response.parsed_body["code"]

    # Real JPEG lands in the conversation as one message with an attachment.
    assert_difference -> { @chat.messages.count }, 1 do
      post "/api/v1/companion/phone/photo_requests/#{req_id}/photo",
        params: { file: fixture_file_upload("test_photo.jpg", "image/jpeg"), caption: "Here it is" },
        headers: bearer(@credential)
      assert_response :created
    end
    message_id = response.parsed_body.fetch("message_id")

    get "/api/v1/companion_devices/#{@device.to_param}/phone_photo_requests/#{req_id}",
      headers: bearer(@agent_key.raw_token)
    assert_response :success
    assert_equal "completed", response.parsed_body["state"]
    assert_equal message_id, response.parsed_body["message_id"]

    # Purging the message succeeds and resident polling returns completed with nil message_id.
    @chat.messages.find(Message.decode_id(message_id)).destroy!
    get "/api/v1/companion_devices/#{@device.to_param}/phone_photo_requests/#{req_id}",
      headers: bearer(@agent_key.raw_token)
    assert_response :success
    assert_equal "completed", response.parsed_body["state"]
    assert_nil response.parsed_body["message_id"]
  end

  test "revoking a grant on Devices after ack blocks the photo upload from reaching the conversation" do
    @device.grant_phone_action!(agent: @agent, action: "photo", chat: @chat, actor: @owner)

    post "/api/v1/companion_devices/#{@device.to_param}/phone_photo_requests",
      params: { chat_id: @chat.to_param }, headers: bearer(@agent_key.raw_token), as: :json
    assert_response :accepted
    req_id = response.parsed_body.fetch("id")

    post "/api/v1/companion/phone/photo_requests/#{req_id}/ack", headers: bearer(@credential)
    assert_response :ok

    sign_in @owner
    patch account_companion_device_path(@account, @device),
      params: { control: "phone_grant", grant_action: "remove", action_name: "photo",
        resident_id: @agent.to_param, chat_id: @chat.to_param }
    assert_redirected_to account_companion_devices_path(@account)

    assert_no_difference -> { @chat.messages.count } do
      post "/api/v1/companion/phone/photo_requests/#{req_id}/photo",
        params: { file: fixture_file_upload("test_photo.jpg", "image/jpeg") },
        headers: bearer(@credential)
      assert_response :conflict
      assert_equal "cancelled", response.parsed_body["code"]
    end
  end

  private

  def bearer(token)
    { "Authorization" => "Bearer #{token}" }
  end

end
