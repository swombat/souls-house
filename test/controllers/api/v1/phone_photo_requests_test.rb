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
        resident_id: @agent.to_param }
    assert_redirected_to account_companion_devices_path(@account)

    # Resident sees only its own granted phone; another resident sees none.
    get "/api/v1/companion_devices", headers: bearer(@agent_key.raw_token)
    assert_response :success
    phones = response.parsed_body.fetch("phones")
    assert_equal [ @device.to_param ], phones.map { |p| p["id"] }
    assert_equal [ { "action" => "photo" } ], phones.first["grants"]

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
    assert_equal "Here it is", @chat.messages.last.content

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
    @device.grant_phone_action!(agent: @agent, action: "photo", actor: @owner)

    post "/api/v1/companion_devices/#{@device.to_param}/phone_photo_requests",
      params: { chat_id: @chat.to_param }, headers: bearer(@agent_key.raw_token), as: :json
    assert_response :accepted
    req_id = response.parsed_body.fetch("id")

    post "/api/v1/companion/phone/photo_requests/#{req_id}/ack", headers: bearer(@credential)
    assert_response :ok

    sign_in @owner
    patch account_companion_device_path(@account, @device),
      params: { control: "phone_grant", grant_action: "remove", action_name: "photo",
        resident_id: @agent.to_param }
    assert_redirected_to account_companion_devices_path(@account)

    assert_no_difference -> { @chat.messages.count } do
      post "/api/v1/companion/phone/photo_requests/#{req_id}/photo",
        params: { file: fixture_file_upload("test_photo.jpg", "image/jpeg") },
        headers: bearer(@credential)
      assert_response :conflict
      assert_equal "cancelled", response.parsed_body["code"]
    end
  end

  test "a resident's malformed request is refused with a reason" do
    @device.grant_phone_action!(agent: @agent, action: "photo", actor: @owner)
    { { timeout_seconds: "soon" } => "invalid_timeout", { timeout_seconds: [ 30 ] } => "invalid_timeout",
      { timeout_seconds: { s: 30 } } => "invalid_timeout", { timeout_seconds: 301 } => "invalid_timeout",
      { reason: "x" * 241 } => "invalid_reason", { reason: { text: "x" } } => "invalid_reason" }.each do |extra, code|
      ask(extra)
      assert_response :unprocessable_entity, extra.inspect
      assert_equal code, response.parsed_body["error"]
    end
    person = ApiKey.generate_for(@owner, name: "Person", account: @account).raw_token
    ask({}, person)
    assert_response :forbidden, "only a resident asks for a photo"
    ask(chat_id: "nowhere")
    assert_response :not_found
    assert_empty PhonePhotoRequest.where(companion_device: @device)
  end

  test "the phone declines, and only the resident who asked can read the request" do
    @device.grant_phone_action!(agent: @agent, action: "photo", actor: @owner)
    ask(timeout_seconds: 30)
    assert_response :accepted
    request_path = "/api/v1/companion_devices/#{@device.to_param}/phone_photo_requests/#{response.parsed_body.fetch("id")}"
    phone_path = "/api/v1/companion/phone/photo_requests/#{response.parsed_body.fetch("id")}"
    assert_in_delta 30, Time.iso8601(response.parsed_body["deadline"]) - Time.current, 5

    get request_path, headers: bearer(@other_key.raw_token)
    assert_response :not_found
    post "#{phone_path}/decline", headers: bearer("not-the-phone")
    assert_response :unauthorized

    post "#{phone_path}/decline", headers: bearer(@credential)
    assert_response :ok
    get request_path, headers: bearer(@agent_key.raw_token)
    assert_equal "declined", response.parsed_body["state"]
  end

  test "the phone's photo must be a file, of a kind we take, within the limit, and from the phone that was asked" do
    @device.grant_phone_action!(agent: @agent, action: "photo", actor: @owner)
    ask
    photo_path = "/api/v1/companion/phone/photo_requests/#{response.parsed_body.fetch("id")}/photo"

    post photo_path, params: { file: "photo.jpg" }, headers: bearer(@credential)
    assert_equal [ 422, "file_required" ], [ response.status, response.parsed_body["code"] ]
    stub_const(PhonePhotoRequest, :MAX_PHOTO_BYTES, 10) do
      post photo_path, params: { file: fixture_file_upload("test_photo.jpg", "image/jpeg") }, headers: bearer(@credential)
      assert_equal [ 413, "too_large" ], [ response.status, response.parsed_body["code"] ]
    end

    secret = "shpi_#{SecureRandom.urlsafe_base64(32)}"
    _grant, token = PhoneEnrollment.open!(account: @account, user: @owner,
      installation_digest: PhoneEnrollment.digest(secret), name: "Second phone", request_id: "phone-2")
    second_phone = PhoneEnrollment.redeem!(token, secret, "phone-2").fetch("device_credential")
    post photo_path, params: { file: fixture_file_upload("test_photo.jpg", "image/jpeg") }, headers: bearer(second_phone)
    assert_equal [ 404, "not_found" ], [ response.status, response.parsed_body["code"] ]

    assert_empty @chat.messages
    post photo_path, params: { file: fixture_file_upload("test_image.png", "image/jpeg") }, headers: bearer(@credential)
    assert_response :created
    assert_equal "image/png", @chat.messages.sole.attachments.sole.content_type
  end

  test "a request nobody answers reads as expired" do
    @device.grant_phone_action!(agent: @agent, action: "photo", actor: @owner)
    ask(timeout_seconds: 30)
    request_path = "/api/v1/companion_devices/#{@device.to_param}/phone_photo_requests/#{response.parsed_body.fetch("id")}"
    travel 31.seconds do
      get request_path, headers: bearer(@agent_key.raw_token)
      assert_equal "expired", response.parsed_body["state"]
    end
  end

  private

  def ask(params = {}, token = @agent_key.raw_token)
    post "/api/v1/companion_devices/#{@device.to_param}/phone_photo_requests",
      params: { chat_id: @chat.to_param }.merge(params), headers: bearer(token), as: :json
  end

  def bearer(token)
    { "Authorization" => "Bearer #{token}" }
  end

end
