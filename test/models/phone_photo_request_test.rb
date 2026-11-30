require "test_helper"

class PhonePhotoRequestTest < ActiveSupport::TestCase

  setup do
    @account = accounts(:team_account)
    @owner = users(:user_1)
    @other_member = users(:existing_user)
    @agent = Agent.create!(account: @account, name: "Mira Test", system_prompt: "test", active: true)
    @chat_a = Chat.create!(account: @account, title: "Room A")
    @chat_b = Chat.create!(account: @account, title: "Room B")
    @chat_a.agents << @agent
    @chat_b.agents << @agent

    @secret = "shpi_#{SecureRandom.urlsafe_base64(32)}"
    @digest = PhoneEnrollment.digest(@secret)
    _grant, token = PhoneEnrollment.open!(account: @account, user: @owner, installation_digest: @digest,
      name: "Daniel's iPhone", request_id: "phone-1")
    @credential = PhoneEnrollment.redeem!(token, @secret, "phone-1").fetch("device_credential")
    @device = CompanionDevice.authenticate(@credential)
    @device.update!(connection_epoch: "fg-epoch-1")
  end

  test "a photo grant is per resident and action, only the owner can add it, and requests still need a shared conversation" do
    assert_raises(CompanionDevice::Pocket::NotOwner) do
      @device.grant_phone_action!(agent: @agent, action: "photo", actor: @other_member)
    end

    assert @device.grant_phone_action!(agent: @agent, action: "photo", actor: @owner)
    assert_not @device.grant_phone_action!(agent: @agent, action: "photo", actor: @owner)
    assert @device.phone_grant_allowed?(agent: @agent, action: "photo", chat: @chat_a)
    assert @device.phone_grant_allowed?(agent: @agent, action: "photo", chat: @chat_b)

    elsewhere = Chat.create!(account: @account, title: "Room without the resident")
    assert_not @device.phone_grant_allowed?(agent: @agent, action: "photo", chat: elsewhere)
    error = assert_raises(PhonePhotoRequest::Refused) do
      PhonePhotoRequest.start!(device: @device, agent: @agent, chat: elsewhere)
    end
    assert_equal "grant_denied", error.code

    other = Agent.create!(account: @account, name: "Not granted", system_prompt: "test", active: true)
    @chat_a.agents << other
    assert_not @device.phone_grant_allowed?(agent: other, action: "photo", chat: @chat_a)
  end

  test "a grant stored with a conversation reads as the resident-wide grant and revokes whole" do
    @device.update!(policy: @device.policy.merge("phone_grants" => [
      { "resident_id" => @agent.to_param, "action" => "photo", "chat_id" => @chat_a.to_param },
      { "resident_id" => @agent.to_param, "action" => "photo", "chat_id" => @chat_b.to_param }
    ]))
    assert_equal [ { "resident_id" => @agent.to_param, "action" => "photo" } ], @device.phone_grants
    assert @device.phone_grant_allowed?(agent: @agent, action: "photo", chat: @chat_b)

    assert @device.revoke_phone_action!(resident_id: @agent.to_param, action: "photo", actor: @owner)
    assert_equal [], @device.reload.phone_grants
    assert_not @device.phone_grant_allowed?(agent: @agent, action: "photo", chat: @chat_a)
  end

  test "foreground-only: without a live connection the phone reports unavailable" do
    @device.grant_phone_action!(agent: @agent, action: "photo", actor: @owner)
    @device.update!(connection_epoch: nil)

    error = assert_raises(PhonePhotoRequest::Refused) do
      PhonePhotoRequest.start!(device: @device, agent: @agent, chat: @chat_a)
    end
    assert_equal "phone_unavailable", error.code
  end

  test "acknowledge and publish_photo post one message with attachment, even across a brief socket drop" do
    @device.grant_phone_action!(agent: @agent, action: "photo", actor: @owner)
    req = PhonePhotoRequest.start!(device: @device, agent: @agent, chat: @chat_a, reason: "Show the desk")
    assert_equal "pending", req.state
    assert_nil req.shown_at

    req.acknowledge!(device: @device)
    assert_equal "shown", req.reload.state
    assert req.shown_at.present?

    # Simulate the mobile camera briefly dropping the foreground socket before Send.
    @device.update!(connection_epoch: nil)

    file = Rack::Test::UploadedFile.new(file_fixture("test_photo.jpg"), "image/jpeg")
    assert_difference -> { @chat_a.messages.count }, 1 do
      result = req.publish_photo!(device: @device, file: file, caption: "Here it is")
      assert result.created?
      # Retry of the same request returns duplicate without posting again.
      dup = req.publish_photo!(device: @device, file: file, caption: "Here it is")
      assert dup.duplicate?
    end
    assert_equal "completed", req.reload.state
    assert_equal @device, req.message.companion_device
    assert req.message.attachments.attached?
  end

  test "revoking the grant after capture and before Send prevents any attachment from reaching the chat" do
    @device.grant_phone_action!(agent: @agent, action: "photo", actor: @owner)
    req = PhonePhotoRequest.start!(device: @device, agent: @agent, chat: @chat_a)
    req.acknowledge!(device: @device)

    assert @device.revoke_phone_action!(resident_id: @agent.to_param, action: "photo", actor: @owner)
    assert_equal "cancelled", req.reload.state

    file = Rack::Test::UploadedFile.new(file_fixture("test_photo.jpg"), "image/jpeg")
    assert_no_difference -> { @chat_a.messages.count } do
      error = assert_raises(PhonePhotoRequest::Refused) { req.publish_photo!(device: @device, file: file) }
      assert_equal "cancelled", error.code
    end
  end

  test "expiry, pause, device removal, or losing chat access after capture blocks Send" do
    @device.grant_phone_action!(agent: @agent, action: "photo", actor: @owner)
    file = Rack::Test::UploadedFile.new(file_fixture("test_photo.jpg"), "image/jpeg")

    # Expiry after ack, before Send.
    req = PhonePhotoRequest.start!(device: @device, agent: @agent, chat: @chat_a, timeout_seconds: 30)
    req.acknowledge!(device: @device)
    travel 31.seconds
    assert_no_difference -> { @chat_a.messages.count } do
      error = assert_raises(PhonePhotoRequest::Refused) { req.publish_photo!(device: @device, file: file) }
      assert_equal "expired", error.code
    end
    assert_equal "expired", req.reload.state
    travel_back

    # Resident removed from the conversation after ack, before Send.
    req2 = PhonePhotoRequest.start!(device: @device, agent: @agent, chat: @chat_a)
    req2.acknowledge!(device: @device)
    @chat_a.chat_agents.where(agent: @agent).delete_all
    assert_no_difference -> { @chat_a.messages.count } do
      error = assert_raises(PhonePhotoRequest::Refused) { req2.publish_photo!(device: @device, file: file) }
      assert_equal "grant_revoked", error.code
    end
    @chat_a.agents << @agent
    req2.update!(state: "cancelled", completed_at: Time.current)

    # Phone paused after ack, before Send.
    req3 = PhonePhotoRequest.start!(device: @device, agent: @agent, chat: @chat_a)
    req3.acknowledge!(device: @device)
    @device.apply_control!("pause")
    assert_equal "cancelled", req3.reload.state
    assert_no_difference -> { @chat_a.messages.count } do
      error = assert_raises(PhonePhotoRequest::Refused) { req3.publish_photo!(device: @device, file: file) }
      assert_equal "unauthorized", error.code
    end
  end

  test "declining a request ends it with no message posted" do
    @device.grant_phone_action!(agent: @agent, action: "photo", actor: @owner)
    req = PhonePhotoRequest.start!(device: @device, agent: @agent, chat: @chat_a)
    req.decline!(device: @device)
    assert_equal "declined", req.reload.state

    file = Rack::Test::UploadedFile.new(file_fixture("test_photo.jpg"), "image/jpeg")
    assert_no_difference -> { @chat_a.messages.count } do
      error = assert_raises(PhonePhotoRequest::Refused) { req.publish_photo!(device: @device, file: file) }
      assert_equal "declined", error.code
    end
  end

  test "credential rotation takes effect inside the lock for ack, decline, send, and completed retries" do
    @device.grant_phone_action!(agent: @agent, action: "photo", actor: @owner)
    old_digest = @device.credential_digest

    req = PhonePhotoRequest.start!(device: @device, agent: @agent, chat: @chat_a)
    file = Rack::Test::UploadedFile.new(file_fixture("test_photo.jpg"), "image/jpeg")

    # Rotate credential via re-enrolment on the same installation (device stays active).
    _grant, token = PhoneEnrollment.open!(account: @account, user: @owner, installation_digest: @digest,
      name: "Daniel's iPhone", request_id: "phone-rotate")
    rotated = PhoneEnrollment.redeem!(token, @secret, "phone-rotate").fetch("device_credential")
    new_digest = CompanionDevice.digest(rotated)
    assert_not_equal old_digest, new_digest

    assert_equal "unauthorized",
      assert_raises(PhonePhotoRequest::Refused) { req.acknowledge!(device: @device, credential_digest: old_digest) }.code
    assert_equal "unauthorized",
      assert_raises(PhonePhotoRequest::Refused) { req.decline!(device: @device, credential_digest: old_digest) }.code
    assert_no_difference -> { @chat_a.messages.count } do
      assert_equal "unauthorized",
        assert_raises(PhonePhotoRequest::Refused) { req.publish_photo!(device: @device, file: file, credential_digest: old_digest) }.code
    end

    # Current credential succeeds; then a second rotation blocks completed-response retries too.
    req.acknowledge!(device: @device, credential_digest: new_digest)
    req.publish_photo!(device: @device, file: file, credential_digest: new_digest)
    assert_equal "completed", req.reload.state

    _grant2, token2 = PhoneEnrollment.open!(account: @account, user: @owner, installation_digest: @digest,
      name: "Daniel's iPhone", request_id: "phone-rotate-2")
    PhoneEnrollment.redeem!(token2, @secret, "phone-rotate-2")
    assert_equal "unauthorized",
      assert_raises(PhonePhotoRequest::Refused) { req.publish_photo!(device: @device, file: file, credential_digest: new_digest) }.code
  end

  test "deleting a chat or purging a posted message is never blocked by photo requests" do
    @device.grant_phone_action!(agent: @agent, action: "photo", actor: @owner)
    req = PhonePhotoRequest.start!(device: @device, agent: @agent, chat: @chat_a)
    file = Rack::Test::UploadedFile.new(file_fixture("test_photo.jpg"), "image/jpeg")
    result = req.publish_photo!(device: @device, file: file)
    assert_equal result.message.id, req.reload.message_id

    # Purging the posted message nullifies message_id and a retry refuses without re-posting.
    result.message.destroy!
    assert_nil req.reload.message_id
    assert_equal "completed", req.state
    assert_no_difference -> { @chat_a.messages.count } do
      error = assert_raises(PhonePhotoRequest::Refused) { req.publish_photo!(device: @device, file: file) }
      assert_equal "completed", error.code
    end

    # Hard-deleting the chat cascades and removes its photo request rows.
    assert_difference -> { PhonePhotoRequest.where(id: req.id).count }, -1 do
      @chat_a.destroy!
    end
  end

  test "expire_if_past! on a stale snapshot cannot overwrite a concurrent terminal state" do
    @device.grant_phone_action!(agent: @agent, action: "photo", actor: @owner)
    req = PhonePhotoRequest.start!(device: @device, agent: @agent, chat: @chat_a, timeout_seconds: 30)
    stale_snapshot = PhonePhotoRequest.find(req.id)

    file = Rack::Test::UploadedFile.new(file_fixture("test_photo.jpg"), "image/jpeg")
    req.publish_photo!(device: @device, file: file)
    assert_equal "completed", req.reload.state

    travel 31.seconds do
      stale_snapshot.expire_if_past!
    end
    assert_equal "completed", req.reload.state
  end

end
