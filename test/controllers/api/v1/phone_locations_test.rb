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
      name: "Daniel's Pixel", request_id: "phone-loc-1", capabilities: %w[camera location])
    @credential = PhoneEnrollment.redeem!(token, @secret, "phone-loc-1").fetch("device_credential")
    @device = CompanionDevice.authenticate(@credential)
  end

  test "default phone enrollment keeps location off until a shell explicitly reports support" do
    secret = "shpi_#{SecureRandom.urlsafe_base64(32)}"
    _grant, token = PhoneEnrollment.open!(account: @account, user: @owner,
      installation_digest: PhoneEnrollment.digest(secret), name: "Old Shell", request_id: "phone-old-1")
    cred = PhoneEnrollment.redeem!(token, secret, "phone-old-1").fetch("device_credential")
    old_device = CompanionDevice.authenticate(cred)
    assert_equal %w[camera], old_device.offered_capabilities

    # Upgrading the app in-place advertises location on session creation without re-enrolling.
    post "/api/v1/companion/session",
      params: { request_id: "phone-upgrade-1", capabilities: %w[camera location unknown_cap] },
      headers: bearer(cred), as: :json
    assert_response :created
    assert_equal %w[camera location], old_device.reload.offered_capabilities
  end

  test "resident without location grant is refused; share once pins audience, sets no-store, and expires after 15 minutes" do
    # Ungranted resident cannot read location.
    get "/api/v1/companion_devices/#{@device.to_param}/phone_location", headers: bearer(@agent_key.raw_token)
    assert_response :forbidden
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "not_granted", response.parsed_body["error"]

    # Phone cannot share once when no resident is granted yet.
    post "/api/v1/companion/phone/location",
      params: { mode: "once", latitude: 41.3874, longitude: 2.1686, accuracy_meters: 12.5 },
      headers: bearer(@credential), as: :json
    assert_response :conflict
    assert_equal "no_residents_allowed", response.parsed_body["code"]

    # Owner grants only @agent, then shares once.
    sign_in @owner
    patch account_companion_device_path(@account, @device),
      params: { control: "phone_grant", grant_action: "set", action_name: "location",
        resident_ids: [ @agent.to_param ], grant_revision: @device.grant_revision }
    assert_redirected_to account_companion_devices_path(@account)

    post "/api/v1/companion/phone/location",
      params: { mode: "once", latitude: 41.3874, longitude: 2.1686, accuracy_meters: 12.5 },
      headers: bearer(@credential), as: :json
    assert_response :ok
    assert_equal "once", response.parsed_body["mode"]
    assert response.parsed_body["share_id"].present?

    # Adding @other_agent to standing grants AFTER the one-off share must NOT disclose the earlier fix.
    @device.reload
    patch account_companion_device_path(@account, @device),
      params: { control: "phone_grant", grant_action: "set", action_name: "location",
        resident_ids: [ @agent.to_param, @other_agent.to_param ], grant_revision: @device.grant_revision }
    assert_redirected_to account_companion_devices_path(@account)

    get "/api/v1/companion_devices/#{@device.to_param}/phone_location", headers: bearer(@other_key.raw_token)
    assert_response :success
    assert_equal "unavailable", response.parsed_body["status"]
    assert_equal "not_in_share", response.parsed_body["reason"]

    # Original recipient reads the fix cleanly.
    get "/api/v1/companion_devices/#{@device.to_param}/phone_location", headers: bearer(@agent_key.raw_token)
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "available", response.parsed_body["status"]
    assert_in_delta 41.3874, response.parsed_body["latitude"], 0.0001

    # After 15 minutes, scheduled sweep purges the unread expired row.
    travel 16.minutes do
      CompanionSweepJob.perform_now
      assert_nil PhoneLocationShare.find_by(companion_device: @device)
    end
  end

  test "live location binds callbacks and stops to share_id; Stop then new Start rejects old callbacks" do
    @device.grant_phone_action!(agent: @agent, action: "location", actor: @owner)
    @device.grant_phone_action!(agent: @other_agent, action: "location", actor: @owner)

    # Start live share #1.
    post "/api/v1/companion/phone/location",
      params: { mode: "live", share_action: "start", duration: "1h", latitude: 41.38, longitude: 2.17, accuracy_meters: 8.0 },
      headers: bearer(@credential), as: :json
    assert_response :ok
    share_1 = response.parsed_body.fetch("share_id")

    # Push a fix bound to share #1.
    post "/api/v1/companion/phone/location",
      params: { mode: "live", share_id: share_1, latitude: 41.39, longitude: 2.18, accuracy_meters: 5.0 },
      headers: bearer(@credential), as: :json
    assert_response :ok

    # Revoking one resident cuts them off immediately without interrupting the other.
    @device.revoke_phone_action!(resident_id: @other_agent.to_param, action: "location", actor: @owner)
    get "/api/v1/companion_devices/#{@device.to_param}/phone_location", headers: bearer(@other_key.raw_token)
    assert_response :forbidden

    # Stale status reported when no fix arrives for >10m.
    travel 12.minutes do
      get "/api/v1/companion_devices/#{@device.to_param}/phone_location", headers: bearer(@agent_key.raw_token)
      assert_response :success
      assert_equal "stale", response.parsed_body["status"]
    end

    # Stop share #1, then start share #2.
    sign_in @owner
    patch account_companion_device_path(@account, @device),
      params: { control: "phone_location", location_action: "stop", share_id: share_1 }
    assert_redirected_to account_companion_devices_path(@account)
    assert_nil PhoneLocationShare.find_by(companion_device: @device)

    post "/api/v1/companion/phone/location",
      params: { mode: "live", share_action: "start", duration: "1h", latitude: 41.40, longitude: 2.20, accuracy_meters: 6.0 },
      headers: bearer(@credential), as: :json
    assert_response :ok
    share_2 = response.parsed_body.fetch("share_id")
    assert_not_equal share_1, share_2

    # Queued callback from share #1 cannot overwrite share #2.
    post "/api/v1/companion/phone/location",
      params: { mode: "live", share_id: share_1, latitude: 40.00, longitude: 1.00, accuracy_meters: 9.0 },
      headers: bearer(@credential), as: :json
    assert_response :conflict
    assert_equal "not_sharing", response.parsed_body["code"]

    # Queued stop from share #1 cannot stop share #2.
    delete "/api/v1/companion/phone/location", params: { share_id: share_1 }, headers: bearer(@credential), as: :json
    assert_response :ok
    assert_equal true, response.parsed_body["active"]
    assert_equal share_2, response.parsed_body["share_id"]

    # Share #2's coordinates remain intact.
    get "/api/v1/companion_devices/#{@device.to_param}/phone_location", headers: bearer(@agent_key.raw_token)
    assert_response :success
    assert_in_delta 41.40, response.parsed_body["latitude"], 0.0001

    # Expired live update commits the purge even though it returns 409.
    travel 65.minutes do
      post "/api/v1/companion/phone/location",
        params: { mode: "live", share_id: share_2, latitude: 41.41, longitude: 2.21 },
        headers: bearer(@credential), as: :json
      assert_response :conflict
      assert_equal "not_sharing", response.parsed_body["code"]
      assert_nil PhoneLocationShare.find_by(companion_device: @device)
    end
  end

  test "until_stopped live share is bounded by an unattended lease and purged if the phone goes offline" do
    @device.grant_phone_action!(agent: @agent, action: "location", actor: @owner)

    post "/api/v1/companion/phone/location",
      params: { mode: "live", share_action: "start", duration: "until_stopped", latitude: 41.38, longitude: 2.17 },
      headers: bearer(@credential), as: :json
    assert_response :ok
    share_id = response.parsed_body.fetch("share_id")

    # A fix after 20 minutes renews the 30-minute unattended lease.
    travel 20.minutes do
      post "/api/v1/companion/phone/location",
        params: { mode: "live", share_id: share_id, latitude: 41.39, longitude: 2.18 },
        headers: bearer(@credential), as: :json
      assert_response :ok
    end

    # Going offline for >30 minutes after the last fix expires and purges the share.
    travel 55.minutes do
      get "/api/v1/companion_devices/#{@device.to_param}/phone_location", headers: bearer(@agent_key.raw_token)
      assert_response :success
      assert_equal "unavailable", response.parsed_body["status"]
      assert_equal "expired", response.parsed_body["reason"]
      assert_nil PhoneLocationShare.find_by(companion_device: @device)
    end
  end

  test "timed live share expires on unattended lease if phone loses contact even after an audience edit" do
    @device.grant_phone_action!(agent: @agent, action: "location", actor: @owner)
    @device.grant_phone_action!(agent: @other_agent, action: "location", actor: @owner)

    post "/api/v1/companion/phone/location",
      params: { mode: "live", share_action: "start", duration: "4h", latitude: 41.38, longitude: 2.17 },
      headers: bearer(@credential), as: :json
    assert_response :ok

    # An audience edit at +20m touches updated_at, but must not renew last_reported_at.
    travel 20.minutes do
      @device.revoke_phone_action!(resident_id: @other_agent.to_param, action: "location", actor: @owner)
      assert PhoneLocationShare.exists?(companion_device: @device)
    end

    # At +35m (well before the 4h expires_at, and only 15m after the audience edit),
    # the unattended lease has elapsed because the phone has not reported since start.
    travel 35.minutes do
      share = PhoneLocationShare.find_by(companion_device: @device)
      assert share.expired?
      assert_equal 1, PhoneLocationShare.sweep!
      assert_nil PhoneLocationShare.find_by(companion_device: @device)
    end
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

    @device.grant_phone_action!(agent: @agent, action: "location", actor: @owner)
    post "/api/v1/companion/phone/location",
      params: { mode: "live", share_action: "start", duration: "4h", latitude: 41.38, longitude: 2.17 },
      headers: bearer(@credential), as: :json
    assert_response :ok

    @device.apply_control!("pause")
    assert_not PhoneLocationShare.exists?(companion_device: @device)
  end

  test "re-granting a revoked resident does not restore access to an earlier fix, and Stop without share_id is refused" do
    @device.grant_phone_action!(agent: @agent, action: "location", actor: @owner)
    @device.grant_phone_action!(agent: @other_agent, action: "location", actor: @owner)

    post "/api/v1/companion/phone/location",
      params: { mode: "live", share_action: "start", duration: "1h", latitude: 41.38, longitude: 2.17 },
      headers: bearer(@credential), as: :json
    assert_response :ok
    share_id = response.parsed_body.fetch("share_id")

    # Revoke @other_agent, then re-grant them while the old share is still active.
    @device.revoke_phone_action!(resident_id: @other_agent.to_param, action: "location", actor: @owner)
    @device.grant_phone_action!(agent: @other_agent, action: "location", actor: @owner)

    # Re-granted resident still cannot read the earlier share.
    get "/api/v1/companion_devices/#{@device.to_param}/phone_location", headers: bearer(@other_key.raw_token)
    assert_response :success
    assert_equal "unavailable", response.parsed_body["status"]
    assert_equal "not_in_share", response.parsed_body["reason"]

    # Device DELETE without share_id is refused with 422 and leaves the share active.
    delete "/api/v1/companion/phone/location", headers: bearer(@credential), as: :json
    assert_response :unprocessable_entity
    assert_equal "share_id_required", response.parsed_body["code"]
    assert PhoneLocationShare.exists?(companion_device: @device)

    # Web Stop without share_id leaves the share active.
    sign_in @owner
    patch account_companion_device_path(@account, @device),
      params: { control: "phone_location", location_action: "stop" }
    assert_redirected_to account_companion_devices_path(@account)
    assert PhoneLocationShare.exists?(companion_device: @device)

    # Web Stop with the matching share_id stops and clears it.
    patch account_companion_device_path(@account, @device),
      params: { control: "phone_location", location_action: "stop", share_id: share_id }
    assert_redirected_to account_companion_devices_path(@account)
    assert_not PhoneLocationShare.exists?(companion_device: @device)
  end

  test "phone_location_stopped broadcast carries the stopped share_id" do
    @device.grant_phone_action!(agent: @agent, action: "location", actor: @owner)

    post "/api/v1/companion/phone/location",
      params: { mode: "live", share_action: "start", duration: "1h" },
      headers: bearer(@credential), as: :json
    assert_response :ok
    share_id = response.parsed_body.fetch("share_id")

    broadcasts = []
    orig = CompanionChannel.method(:broadcast_to)
    CompanionChannel.define_singleton_method(:broadcast_to) { |dev, payload| broadcasts << [ dev, payload ] }
    begin
      delete "/api/v1/companion/phone/location",
        params: { share_id: share_id },
        headers: bearer(@credential), as: :json
      assert_response :ok
    ensure
      CompanionChannel.define_singleton_method(:broadcast_to, orig)
    end

    stopped = broadcasts.find { |dev, payload| dev.id == @device.id && payload[:type] == "phone_location_stopped" }
    assert stopped, "expected phone_location_stopped broadcast"
    assert_equal share_id, stopped[1][:share_id]
  end

  test "exact coordinates and capture time never appear in request or SQL bind logs" do
    @device.grant_phone_action!(agent: @agent, action: "location", actor: @owner)

    lat = 41.387412
    lng = 2.168634
    acc = 17.25
    captured = "2026-11-30T12:34:56Z"

    log = StringIO.new
    logger = ActiveSupport::Logger.new(log)
    logger.level = Logger::DEBUG
    prev_rails = Rails.logger
    prev_ar = ActiveRecord::Base.logger
    prev_ac = ActionController::Base.logger
    prev_api = ActionController::API.logger
    Rails.logger = logger
    ActiveRecord::Base.logger = logger
    ActionController::Base.logger = logger
    ActionController::API.logger = logger

    begin
      post "/api/v1/companion/phone/location",
        params: { mode: "once", latitude: lat, longitude: lng, accuracy_meters: acc, captured_at: captured },
        headers: bearer(@credential), as: :json
      assert_response :ok
    ensure
      Rails.logger = prev_rails
      ActiveRecord::Base.logger = prev_ar
      ActionController::Base.logger = prev_ac
      ActionController::API.logger = prev_api
    end

    logged = log.string
    params_line = logged.lines.find { |line| line.include?("Parameters:") && line.include?("latitude") }
    assert params_line, "expected request Parameters log line"
    %w[latitude longitude accuracy_meters captured_at].each do |field|
      assert_match(/"#{field}"\s*=>\s*"\[FILTERED\]"/, params_line)
    end

    sql_line = logged.lines.find { |line| line.include?('INSERT INTO "phone_location_shares"') }
    assert sql_line, "expected phone_location_shares INSERT SQL log line"
    %w[latitude longitude accuracy_meters captured_at].each do |field|
      assert_match(/\["#{field}",\s*"\[FILTERED\]"\]/, sql_line)
    end

    assert_not_includes logged, lat.to_s
    assert_not_includes logged, lng.to_s
    assert_not_includes logged, acc.to_s
    assert_not_includes logged, "12:34:56"
  end

  private

  def bearer(token)
    { "Authorization" => "Bearer #{token}" }
  end

end
