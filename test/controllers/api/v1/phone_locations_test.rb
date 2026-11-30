require "test_helper"

class Api::V1::PhoneLocationsTest < ActionDispatch::IntegrationTest

  setup do
    @account = accounts(:team_account)
    @owner = users(:user_1)
    @agent = Agent.create!(account: @account, name: "Mira Loc", system_prompt: "test", active: true, runtime: "external")
    @other_agent = Agent.create!(account: @account, name: "Lume Loc", system_prompt: "test", active: true, runtime: "external")
    @agent_key = ApiKey.generate_for(@owner, name: "Mira Key", agent: @agent)
    @other_key = ApiKey.generate_for(@owner, name: "Lume Key", agent: @other_agent)

    @secret = "shpi_#{SecureRandom.urlsafe_base64(32)}"
    @digest = PhoneEnrollment.digest(@secret)
    _grant, token = PhoneEnrollment.open!(account: @account, user: @owner, installation_digest: @digest,
      name: "Daniel's Pixel", request_id: "phone-loc-1")
    @credential = PhoneEnrollment.redeem!(token, @secret, "phone-loc-1").fetch("device_credential")
    @device = CompanionDevice.authenticate(@credential)
  end

  test "resident without location grant is refused; share once expires after 15 minutes and wipes coordinates" do
    # Ungranted resident cannot read location.
    get "/api/v1/companion_devices/#{@device.to_param}/phone_location", headers: bearer(@agent_key.raw_token)
    assert_response :forbidden
    assert_equal "not_granted", response.parsed_body["error"]

    # Phone cannot share once when no resident is granted yet.
    post "/api/v1/companion/phone/location",
      params: { mode: "once", latitude: 41.3874, longitude: 2.1686, accuracy_meters: 12.5 },
      headers: bearer(@credential), as: :json
    assert_response :conflict
    assert_equal "no_residents_allowed", response.parsed_body["code"]

    # Owner grants both residents via Devices bulk save.
    sign_in @owner
    patch account_companion_device_path(@account, @device),
      params: { control: "phone_grant", grant_action: "set", action_name: "location",
        resident_ids: [ @agent.to_param, @other_agent.to_param ], grant_revision: @device.grant_revision }
    assert_redirected_to account_companion_devices_path(@account)

    # Granted resident sees unavailable when not sharing yet.
    get "/api/v1/companion_devices/#{@device.to_param}/phone_location", headers: bearer(@agent_key.raw_token)
    assert_response :success
    assert_equal "unavailable", response.parsed_body["status"]
    assert_equal "not_sharing", response.parsed_body["reason"]

    # Phone shares once.
    post "/api/v1/companion/phone/location",
      params: { mode: "once", latitude: 41.3874, longitude: 2.1686, accuracy_meters: 12.5 },
      headers: bearer(@credential), as: :json
    assert_response :ok
    assert_equal "once", response.parsed_body["mode"]
    assert response.parsed_body["expires_at"].present?

    # Both granted residents read the live fix.
    get "/api/v1/companion_devices/#{@device.to_param}/phone_location", headers: bearer(@agent_key.raw_token)
    assert_response :success
    assert_equal "available", response.parsed_body["status"]
    assert_in_delta 41.3874, response.parsed_body["latitude"], 0.0001
    assert_in_delta 2.1686, response.parsed_body["longitude"], 0.0001
    assert_equal 12.5, response.parsed_body["accuracy_meters"]

    # After 15 minutes, reading expires and deletes the stored row.
    travel 16.minutes do
      get "/api/v1/companion_devices/#{@device.to_param}/phone_location", headers: bearer(@agent_key.raw_token)
      assert_response :success
      assert_equal "unavailable", response.parsed_body["status"]
      assert_equal "expired", response.parsed_body["reason"]
      assert_nil PhoneLocationShare.find_by(companion_device: @device)
    end
  end

  test "live location updates, stale status, single-resident revocation, stop wipes fix and blocks stray updates" do
    @device.grant_phone_action!(agent: @agent, action: "location", actor: @owner)
    @device.grant_phone_action!(agent: @other_agent, action: "location", actor: @owner)

    # Start live sharing for 1h.
    post "/api/v1/companion/phone/location",
      params: { mode: "live", share_action: "start", duration: "1h", latitude: 41.38, longitude: 2.17, accuracy_meters: 8.0 },
      headers: bearer(@credential), as: :json
    assert_response :ok
    assert_equal "live", response.parsed_body["mode"]

    # Push a newer background fix.
    post "/api/v1/companion/phone/location",
      params: { mode: "live", latitude: 41.39, longitude: 2.18, accuracy_meters: 5.0 },
      headers: bearer(@credential), as: :json
    assert_response :ok

    # Revoking one resident cuts them off immediately without interrupting the other.
    @device.revoke_phone_action!(resident_id: @other_agent.to_param, action: "location", actor: @owner)

    get "/api/v1/companion_devices/#{@device.to_param}/phone_location", headers: bearer(@other_key.raw_token)
    assert_response :forbidden
    assert_equal "not_granted", response.parsed_body["error"]

    get "/api/v1/companion_devices/#{@device.to_param}/phone_location", headers: bearer(@agent_key.raw_token)
    assert_response :success
    assert_equal "available", response.parsed_body["status"]
    assert_in_delta 41.39, response.parsed_body["latitude"], 0.0001

    # When no update has arrived for >10 minutes (but before 1h expiry), status is explicitly stale.
    travel 12.minutes do
      get "/api/v1/companion_devices/#{@device.to_param}/phone_location", headers: bearer(@agent_key.raw_token)
      assert_response :success
      assert_equal "stale", response.parsed_body["status"]
      assert_operator response.parsed_body["age_seconds"], :>=, 720
    end

    # Owner stops sharing from Devices page; coordinates are wiped immediately.
    sign_in @owner
    patch account_companion_device_path(@account, @device),
      params: { control: "phone_location", location_action: "stop" }
    assert_redirected_to account_companion_devices_path(@account)
    assert_nil PhoneLocationShare.find_by(companion_device: @device)

    # A stray background update after Stop is refused with 409 and never resurrects sharing.
    post "/api/v1/companion/phone/location",
      params: { mode: "live", latitude: 41.40, longitude: 2.19, accuracy_meters: 5.0 },
      headers: bearer(@credential), as: :json
    assert_response :conflict
    assert_equal "not_sharing", response.parsed_body["code"]
    assert_nil PhoneLocationShare.find_by(companion_device: @device)
  end

  test "revoking the last location resident or pausing the phone clears any active share" do
    @device.grant_phone_action!(agent: @agent, action: "location", actor: @owner)
    post "/api/v1/companion/phone/location",
      params: { mode: "live", share_action: "start", duration: "until_stopped", latitude: 41.38, longitude: 2.17 },
      headers: bearer(@credential), as: :json
    assert_response :ok
    assert PhoneLocationShare.exists?(companion_device: @device)

    @device.revoke_phone_action!(resident_id: @agent.to_param, action: "location", actor: @owner)
    assert_not PhoneLocationShare.exists?(companion_device: @device)

    # Re-grant, start live again, then pause the device.
    @device.grant_phone_action!(agent: @agent, action: "location", actor: @owner)
    post "/api/v1/companion/phone/location",
      params: { mode: "live", share_action: "start", duration: "4h", latitude: 41.38, longitude: 2.17 },
      headers: bearer(@credential), as: :json
    assert_response :ok

    @device.apply_control!("pause")
    assert_not PhoneLocationShare.exists?(companion_device: @device)
  end

  private

  def bearer(token)
    { "Authorization" => "Bearer #{token}" }
  end

end
