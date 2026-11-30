require "test_helper"

class Api::V1::Companion::TicketsControllerTest < ActionDispatch::IntegrationTest

  setup do
    @account = accounts(:personal_account)
    @user = users(:user_1)
    @secret = "shpi_#{SecureRandom.urlsafe_base64(32)}"
    _grant, token = PhoneEnrollment.open!(account: @account, user: @user,
      installation_digest: PhoneEnrollment.digest(@secret), name: "Pixel 10",
      request_id: "ticket-test-1", capabilities: %w[camera location])
    @credential = PhoneEnrollment.redeem!(token, @secret, "ticket-test-1").fetch("device_credential")
    @device = CompanionDevice.authenticate(@credential)
  end

  test "current credential issues a fresh cable ticket even during the session recovery window" do
    session_result = CompanionDevice.create_session!(@credential, "session-1")
    current_cred = session_result["device_credential"]

    # A second session rotation within 60s would hit RetryConflict, but ticket refresh succeeds.
    assert_raises(CompanionDevice::RetryConflict) { CompanionDevice.create_session!(current_cred, "session-2") }

    post "/api/v1/companion/ticket",
      headers: { "Authorization" => "Bearer #{current_cred}" },
      as: :json

    assert_response :created
    assert_equal "no-store", response.headers["Cache-Control"]
    body = response.parsed_body
    assert_equal @device.to_param, body["device_id"]
    assert body["cable_ticket"].start_with?("shct_")
    assert_not_equal session_result["cable_ticket"], body["cable_ticket"]
    assert_equal @device, CompanionCableTicket.redeem(body["cable_ticket"])
  end

  test "previous credential is rejected with 401 during recovery window" do
    CompanionDevice.create_session!(@credential, "session-1")

    post "/api/v1/companion/ticket",
      headers: { "Authorization" => "Bearer #{@credential}" },
      as: :json

    assert_response :unauthorized
  end

  test "paused device is rejected with 423 and revoked device with 401" do
    @device.update!(paused: true)
    post "/api/v1/companion/ticket",
      headers: { "Authorization" => "Bearer #{@credential}" },
      as: :json
    assert_response :locked

    @device.revoke!(actor: @user)
    post "/api/v1/companion/ticket",
      headers: { "Authorization" => "Bearer #{@credential}" },
      as: :json
    assert_response :unauthorized
  end

  test "phone ticket refresh can upgrade offered capabilities" do
    @device.update!(offered_capabilities: %w[camera])

    post "/api/v1/companion/ticket",
      params: { capabilities: %w[camera location] },
      headers: { "Authorization" => "Bearer #{@credential}" },
      as: :json

    assert_response :created
    assert_equal %w[camera location], @device.reload.offered_capabilities
  end

end
