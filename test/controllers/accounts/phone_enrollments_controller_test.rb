require "test_helper"

class Accounts::PhoneEnrollmentsControllerTest < ActionDispatch::IntegrationTest

  setup do
    @account = accounts(:team_account)
    @owner = users(:user_1)
    @secret = "shpi_#{SecureRandom.urlsafe_base64(32)}"
    @digest = Digest::SHA256.hexdigest(@secret)
  end

  test "the signed-in page opens, native code redeems with the secret, and the phone appears with nothing on" do
    sign_in @owner
    post account_phone_enrollments_path(@account),
      params: { installation_digest: @digest, name: "Daniel's iPhone", device_request_id: "phone-1" }, as: :json
    assert_response :created
    assert_equal "no-store", response.headers["Cache-Control"]
    token = response.parsed_body.fetch("enrollment_token")
    assert_not_includes response.body, @secret

    post api_v1_companion_phone_enroll_path,
      params: { enrollment_token: token, installation_secret: "shpi_#{SecureRandom.urlsafe_base64(32)}",
        device_request_id: "phone-1" }, as: :json
    assert_response :unauthorized

    post api_v1_companion_phone_enroll_path,
      params: { enrollment_token: token, installation_secret: @secret, device_request_id: "phone-1" }, as: :json
    assert_response :created
    assert_equal "phone", response.parsed_body["kind"]
    device = CompanionDevice.authenticate(response.parsed_body.fetch("device_credential"))
    assert_equal @account, device.account

    get account_companion_devices_path(@account)
    assert_response :success
  end

  test "someone outside the house can't open a phone's enrolment there" do
    sign_in users(:confirmed_user)
    post account_phone_enrollments_path(@account),
      params: { installation_digest: @digest, name: "Not mine", device_request_id: "phone-1" }, as: :json
    assert_response :not_found
  end

  test "after a removal the page is told so, and adds the phone again only when asked" do
    sign_in @owner
    _grant, token = PhoneEnrollment.open!(account: @account, user: @owner, installation_digest: @digest,
      name: "Daniel's iPhone", request_id: "phone-1")
    credential = PhoneEnrollment.redeem!(token, @secret, "phone-1").fetch("device_credential")
    CompanionDevice.authenticate(credential).apply_control!("revoke")

    post account_phone_enrollments_path(@account),
      params: { installation_digest: @digest, name: "Daniel's iPhone", device_request_id: "phone-2" }, as: :json
    assert_response :conflict
    assert_equal "removed", response.parsed_body["error"]

    post account_phone_enrollments_path(@account),
      params: { installation_digest: @digest, name: "Daniel's iPhone", device_request_id: "phone-3", readd: true }, as: :json
    assert_response :created
  end

  test "signing out in the app revokes the phone without counting as a removal" do
    _grant, token = PhoneEnrollment.open!(account: @account, user: @owner, installation_digest: @digest,
      name: "Daniel's iPhone", request_id: "phone-1")
    credential = PhoneEnrollment.redeem!(token, @secret, "phone-1").fetch("device_credential")
    post api_v1_companion_revoke_path, headers: { "Authorization" => "Bearer #{credential}" }
    assert_response :no_content
    device = CompanionDevice.find_by(credential_digest: CompanionDevice.digest(credential))
    assert_equal "signed_out", device.revoke_reason
    assert_not PhoneEnrollment.removed_for?(@account, @owner, @digest)
  end

end
