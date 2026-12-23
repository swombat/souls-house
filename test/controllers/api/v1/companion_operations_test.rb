require "test_helper"

class Api::V1::CompanionOperationsTest < ActionDispatch::IntegrationTest

  include ActionCable::TestHelper

  setup do
    @agent = agents(:research_assistant)
    @key = ApiKey.generate_for(users(:user_1), name: "Fixture", agent: @agent)
    grant = CompanionEnrollmentGrant.create!(account: @agent.account, minting_agent: @agent,
      created_by_user: users(:user_1), name: "Fixture", device_request_id: "fixture",
      policy: { "residents" => [ { "id" => @agent.obfuscated_id,
        "volumes" => [ { "volume" => "fixture-volume", "access" => "read" } ], "execute" => false } ] },
      expires_at: 1.hour.from_now)
    @device, @credential = CompanionEnrollmentGrant.enroll!(grant.issue_token!(@agent), "fixture")
    @device.update!(connection_epoch: "epoch")
  end

  test "resident dispatches read and device-only HTTP body returns to its originating actor" do
    post "/api/v1/companion_devices/#{@device.to_param}/operations",
      params: { operation: "read", arguments: { volume: "fixture-volume", path: "fixture" } },
      headers: bearer(@key.raw_token), as: :json
    assert_response :accepted
    id = response.parsed_body.fetch("id")
    post "/api/v1/companion/operations/#{id}/result", params: "fixture bytes",
      headers: bearer(@credential).merge("CONTENT_TYPE" => "application/octet-stream",
        "X-Companion-Epoch" => "epoch", "X-Companion-Revision" => "1", "X-Companion-Format" => "binary")
    assert_response :created
    get "/api/v1/companion_devices/#{@device.to_param}/operations/#{id}/body", headers: bearer(@key.raw_token)
    assert_response :success
    assert_equal "fixture bytes", response.body
    get "/api/v1/companion_devices/#{@device.to_param}/operations/#{id}/body", headers: bearer(@key.raw_token)
    assert_response :gone
  end

  test "a resident lists the computers that grant it something, with only its own grant" do
    other = agents(:code_reviewer)
    other_key = ApiKey.generate_for(users(:user_1), name: "Other", agent: other)
    @device.update!(policy: @device.policy.merge("residents" => @device.policy["residents"] +
      [ { "id" => "someone-else", "volumes" => [ { "volume" => "secret-volume", "access" => "write" } ], "execute" => true } ]))

    get "/api/v1/companion_devices", headers: bearer(@key.raw_token)
    assert_response :success
    computers = response.parsed_body.fetch("computers")
    assert_equal [ @device.to_param ], computers.map { |c| c["id"] }
    mine = computers.first
    assert_equal "Fixture", mine["name"]
    assert mine["connected"]
    assert_equal [ { "volume" => "fixture-volume", "access" => "read" } ], mine["volumes"]
    assert_equal false, mine["execute"]
    assert_not_includes response.body, "secret-volume"

    get "/api/v1/companion_devices", headers: bearer(other_key.raw_token)
    assert_response :success
    assert_equal [], response.parsed_body.fetch("computers")

    @device.update!(revoked_at: Time.current)
    get "/api/v1/companion_devices", headers: bearer(@key.raw_token)
    assert_equal [], response.parsed_body.fetch("computers")
  end

  test "a resident named with nothing granted still sees the computer, with no volumes" do
    @device.update!(policy: { "residents" => [ { "id" => @agent.obfuscated_id, "volumes" => [], "execute" => false } ] })
    get "/api/v1/companion_devices", headers: bearer(@key.raw_token)
    mine = response.parsed_body.fetch("computers").sole
    assert_equal [], mine["volumes"]
    assert_equal false, mine["execute"]
  end

  test "listing computers needs a resident token" do
    get "/api/v1/companion_devices", headers: bearer(ApiKey.generate_for(users(:user_1), name: "Human").raw_token)
    assert_response :forbidden
  end

  test "device can only revoke itself including paused and repeat removal" do
    post "/api/v1/companion/revoke", headers: bearer(@key.raw_token)
    assert_response :unauthorized
    assert_nil @device.reload.revoked_at
    @device.update!(paused: true)
    assert_difference -> { AuditLog.where(action: "companion.device.revoked").count }, 1 do
      post "/api/v1/companion/revoke", headers: bearer(@credential)
      assert_response :no_content
      post "/api/v1/companion/revoke", headers: bearer(@credential)
      assert_response :no_content
    end
    assert @device.reload.revoked_at
    assert_nil CompanionDevice.authenticate(@credential)
  end

  test "device uploads an empty raw error result without storing a body" do
    operation = CompanionOperation.start!(device: @device, agent: @agent, kind: "stat",
      arguments: { "volume" => "fixture-volume", "path" => "protected-fixture" })
    operation.dispatch!

    post "/api/v1/companion/operations/#{operation.to_param}/result", params: "",
      headers: bearer(@credential).merge("CONTENT_TYPE" => "application/octet-stream",
        "X-Companion-Epoch" => "epoch", "X-Companion-Revision" => "1",
        "X-Companion-Format" => "json", "X-Companion-Error" => "denied")

    assert_response :created
    assert_equal "failed", operation.reload.state
    assert_equal "denied", operation.outcome
    assert_nil operation.body
    get "/api/v1/companion_devices/#{@device.to_param}/operations/#{operation.to_param}/body",
      headers: bearer(@key.raw_token)
    assert_response :gone
  end

  test "refusal classes from the companion are kept only when allowlisted" do
    {
      "protected" => "protected", "symlink" => "symlink", "not_found" => "not_found",
      "clock" => "clock", "invalid" => "invalid", "CLOCK" => "failed",
      "linuxfs: symlink refused" => "failed", "Users/someone/Library" => "failed",
      "no such file or directory" => "failed", "PROTECTED" => "failed"
    }.each do |sent, stored|
      operation = CompanionOperation.start!(device: @device, agent: @agent, kind: "stat",
        arguments: { "volume" => "fixture-volume", "path" => "fixture-#{stored}" })
      operation.dispatch!

      post "/api/v1/companion/operations/#{operation.to_param}/result", params: "",
        headers: bearer(@credential).merge("CONTENT_TYPE" => "application/octet-stream",
          "X-Companion-Epoch" => "epoch", "X-Companion-Revision" => "1",
          "X-Companion-Format" => "json", "X-Companion-Error" => sent)

      assert_response :created
      assert_equal "failed", operation.reload.state, sent
      assert_equal stored, operation.outcome, sent
      assert_nil operation.body
    end
  end

  test "device uploads a successful empty raw read result for single use delivery" do
    operation = CompanionOperation.start!(device: @device, agent: @agent, kind: "read",
      arguments: { "volume" => "fixture-volume", "path" => "empty-fixture" })
    operation.dispatch!

    post "/api/v1/companion/operations/#{operation.to_param}/result", params: "",
      headers: bearer(@credential).merge("CONTENT_TYPE" => "application/octet-stream",
        "X-Companion-Epoch" => "epoch", "X-Companion-Revision" => "1", "X-Companion-Format" => "binary")

    assert_response :created
    assert_equal "completed", operation.reload.state
    assert_equal "ok", operation.outcome
    assert_equal "", operation.body.data
    path = "/api/v1/companion_devices/#{@device.to_param}/operations/#{operation.to_param}/body"
    get path, headers: bearer(@key.raw_token)
    assert_response :success
    assert_equal "", response.body
    get path, headers: bearer(@key.raw_token)
    assert_response :gone
  end

  test "previous device credential is not removal authority" do
    result = CompanionDevice.create_session!(@credential, "rotation-fixture")
    post "/api/v1/companion/revoke", headers: bearer(@credential)
    assert_response :unauthorized
    assert_nil @device.reload.revoked_at
    post "/api/v1/companion/revoke", headers: bearer(result.fetch("device_credential"))
    assert_response :no_content
  end

  test "device credential cannot call resident APIs and resident bearer cannot upload device results" do
    post "/api/v1/companion_devices/#{@device.to_param}/operations",
      params: { operation: "drives", arguments: {} }, headers: bearer(@credential), as: :json
    assert_response :unauthorized
    post "/api/v1/companion/operations/not-an-id/result", params: "fixture",
      headers: bearer(@key.raw_token).merge("CONTENT_TYPE" => "application/octet-stream")
    assert_response :unauthorized
  end

  test "missing arguments is valid for discovery but scalar arguments is rejected" do
    post "/api/v1/companion_devices/#{@device.to_param}/operations",
      params: { operation: "drives" }, headers: bearer(@key.raw_token), as: :json
    assert_response :accepted
    post "/api/v1/companion_devices/#{@device.to_param}/operations",
      params: { operation: "read", arguments: "not-an-object" }, headers: bearer(@key.raw_token), as: :json
    assert_response :unprocessable_entity
  end

  test "human owner can pause resume and revoke but resident cannot control the device" do
    path = "/api/v1/companion_devices/#{@device.to_param}"
    patch path, params: { account_id: @agent.account.to_param, control: "pause" },
      headers: bearer(@key.raw_token), as: :json
    assert_response :forbidden
    human = ApiKey.generate_for(users(:user_1), name: "Fixture owner", account: @agent.account)
    %w[pause resume revoke].each do |control|
      patch path, params: { account_id: @agent.account.to_param, control: control },
        headers: bearer(human.raw_token), as: :json
      assert_response :no_content
      internal = "action_cable/#{@device.to_gid_param}"
      if control == "resume"
        assert_no_broadcasts internal
      else
        assert_broadcast_on internal, { type: "disconnect", reconnect: false }
      end
      pubsub_adapter.clear
      @device.reload
      assert_equal control == "pause", @device.paused? unless control == "revoke"
    end
    assert @device.revoked_at
    assert_nil CompanionDevice.authenticate(@credential)
  end

  test "a member manages a computer they added through the API, not one someone else added, and not after leaving" do
    agent = agents(:other_account_agent)
    team = agent.account
    member = users(:existing_user) # team_member: confirmed, role member
    enroll = ->(by, request_id) {
      grant = CompanionEnrollmentGrant.create!(account: team, minting_agent: agent, created_by_user: by,
        name: request_id, device_request_id: request_id, expires_at: 1.hour.from_now,
        policy: { "residents" => [ { "id" => agent.obfuscated_id, "volumes" => [], "execute" => false } ] })
      device, = CompanionEnrollmentGrant.enroll!(grant.issue_token!(agent), request_id)
      device
    }
    theirs = enroll.call(member, "their-mac")
    other = enroll.call(users(:user_1), "team-mac")
    key = ApiKey.generate_for(member, name: "Member", account: team)
    pause = ->(device) {
      patch "/api/v1/companion_devices/#{device.to_param}", params: { account_id: team.to_param, control: "pause" },
        headers: bearer(key.raw_token), as: :json
    }

    pause.call(theirs)
    assert_response :no_content
    assert theirs.reload.paused?

    pause.call(other)
    assert_response :forbidden
    assert_not other.reload.paused?

    # Being a site admin adds nothing on the API; only account roles count.
    member.update!(is_site_admin: true)
    assert member.site_admin
    pause.call(other)
    assert_response :forbidden
    assert_not other.reload.paused?

    theirs.update!(paused: false)
    memberships(:team_member).update!(confirmed_at: nil)
    pause.call(theirs)
    assert_not_equal 204, response.status
    assert_not theirs.reload.paused?
  end

  test "write upload is actor scoped and only the device consumes its dispatched input once" do
    enroll_mutation_fixture
    post "/api/v1/companion_devices/#{@device.to_param}/operations",
      params: { operation: "write", arguments: { volume: "fixture-volume", path: "fixture", input_size: 7 } },
      headers: bearer(@key.raw_token), as: :json
    assert_response :accepted
    id = response.parsed_body.fetch("id")
    operation = CompanionOperation.find(id)
    assert_equal "pending", operation.state
    input_path = "/api/v1/companion_devices/#{@device.to_param}/operations/#{id}/input"
    put input_path, params: "PRIVATE", headers: bearer(@credential).merge("CONTENT_TYPE" => "application/octet-stream")
    assert_response :unauthorized
    other_key = ApiKey.generate_for(users(:user_1), name: "Other fixture", agent: agents(:code_reviewer))
    put input_path, params: "PRIVATE", headers: bearer(other_key.raw_token).merge("CONTENT_TYPE" => "application/octet-stream")
    assert_response :not_found
    assert_nil operation.reload.input
    put input_path, params: "PRIVATE", headers: bearer(@key.raw_token).merge("CONTENT_TYPE" => "application/octet-stream")
    assert_response :created
    assert_equal "dispatched", operation.reload.state
    get "/api/v1/companion/operations/#{id}/input", headers: bearer(@key.raw_token)
    assert_response :unauthorized
    device_headers = bearer(@credential).merge("X-Companion-Epoch" => "epoch", "X-Companion-Revision" => "1")
    get "/api/v1/companion/operations/#{id}/input", headers: device_headers.merge("X-Companion-Epoch" => "other")
    assert_response :gone
    get "/api/v1/companion/operations/#{id}/input", headers: device_headers
    assert_response :success
    assert_equal "PRIVATE", response.body
    get "/api/v1/companion/operations/#{id}/input", headers: device_headers
    assert_response :gone
  end

  test "empty write input dispatches and is consumed only once" do
    enroll_mutation_fixture
    post "/api/v1/companion_devices/#{@device.to_param}/operations",
      params: { operation: "write", arguments: { volume: "fixture-volume", path: "empty-fixture", input_size: 0 } },
      headers: bearer(@key.raw_token), as: :json
    assert_response :accepted
    id = response.parsed_body.fetch("id")
    input_path = "/api/v1/companion_devices/#{@device.to_param}/operations/#{id}/input"
    headers = bearer(@key.raw_token).merge("CONTENT_TYPE" => "application/octet-stream")
    put input_path, params: "", headers: headers
    assert_response :created
    operation = CompanionOperation.find(id)
    assert_equal "dispatched", operation.state
    assert_equal "", operation.input.data
    put input_path, params: "", headers: headers
    assert_response :conflict
    device_headers = bearer(@credential).merge("X-Companion-Epoch" => "epoch", "X-Companion-Revision" => "1")
    get "/api/v1/companion/operations/#{id}/input", headers: device_headers
    assert_response :success
    assert_equal "", response.body
    get "/api/v1/companion/operations/#{id}/input", headers: device_headers
    assert_response :gone
  end

  test "execute result is HTTP bounded rather than the inline JSON limit" do
    enroll_mutation_fixture(execute: true)
    input = '{"argv":["/usr/bin/true"],"cwd":"/"}'
    operation = CompanionOperation.start!(device: @device, agent: @agent, kind: "execute",
      arguments: { "input_size" => input.bytesize, "timeout_seconds" => 300 })
    operation.attach_input!(input)
    operation.dispatch!
    data = { stdout_base64: "eA==" * 20_000, stderr_base64: "", exit_code: 0 }.to_json
    assert_operator data.bytesize, :>, CompanionOperation::MAX_INLINE
    post "/api/v1/companion/operations/#{operation.to_param}/result", params: data,
      headers: bearer(@credential).merge("CONTENT_TYPE" => "application/octet-stream",
        "X-Companion-Epoch" => "epoch", "X-Companion-Revision" => "1", "X-Companion-Format" => "json")
    assert_response :created
    assert_equal "completed", operation.reload.state
  end

  test "a resident works in Chrome: large pages come back as JSON, pictures as bytes" do
    @device.change_resident_authority!(resident_id: @agent.obfuscated_id, browser: true, actor: users(:user_1))
    get "/api/v1/companion_devices", headers: bearer(@key.raw_token)
    assert_equal true, response.parsed_body.fetch("computers").sole.fetch("browser")

    page = { ok: true, data: { text: "word " * 20_000 } }.to_json
    assert_operator page.bytesize, :>, CompanionOperation::MAX_INLINE
    { "json" => [ page, "application/json" ], "binary" => [ "\x89PNG".b, "application/octet-stream" ] }.each do |format, (data, type)|
      post "/api/v1/companion_devices/#{@device.to_param}/operations",
        params: { operation: "browser", arguments: { command: "read_page", tab_id: 4 } }, headers: bearer(@key.raw_token), as: :json
      assert_response :accepted
      id = response.parsed_body.fetch("id")
      post "/api/v1/companion/operations/#{id}/result", params: data,
        headers: bearer(@credential).merge("CONTENT_TYPE" => "application/octet-stream", "X-Companion-Epoch" => "epoch",
          "X-Companion-Revision" => "2", "X-Companion-Format" => format)
      assert_response :created
      get "/api/v1/companion_devices/#{@device.to_param}/operations/#{id}/body", headers: bearer(@key.raw_token)
      assert_equal [ data, type ], [ response.body.b, response.media_type ]
    end
  end

  test "what a computer is asked to do stays out of the request log" do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    logged = filter.filter("operation" => "browser", "arguments" => { "command" => "open", "url" => "https://private.example" })
    assert_equal({ "operation" => "browser", "arguments" => "[FILTERED]" }, logged)
  end

  private

  def enroll_mutation_fixture(execute: false)
    request_id = SecureRandom.hex(12)
    grant = CompanionEnrollmentGrant.create!(account: @agent.account, minting_agent: @agent,
      created_by_user: users(:user_1), name: "Mutation fixture", device_request_id: request_id,
      policy: { "residents" => [ { "id" => @agent.obfuscated_id, "execute" => execute,
        "volumes" => [ { "volume" => "fixture-volume", "access" => "write" } ] } ] },
      expires_at: 1.hour.from_now)
    @device, @credential = CompanionEnrollmentGrant.enroll!(grant.issue_token!(@agent), request_id)
    @device.update!(connection_epoch: "epoch")
  end

  def bearer(value)
    { "Authorization" => "Bearer #{value}" }
  end

  test "human owner switches a resident's desktop and execute without re-enrolling; residents cannot" do
    path = "/api/v1/companion_devices/#{@device.to_param}"
    body = { account_id: @agent.account.to_param, control: "authority", resident_id: @agent.obfuscated_id,
      execute: false, desktop: true }
    patch path, params: body, headers: bearer(@key.raw_token), as: :json
    assert_response :forbidden
    human = ApiKey.generate_for(users(:user_1), name: "Fixture owner", account: @agent.account)
    patch path, params: body.merge(desktop: "yes"), headers: bearer(human.raw_token), as: :json
    assert_response :unprocessable_entity
    patch path, params: body, headers: bearer(human.raw_token), as: :json
    assert_response :success
    # Running work on the device holds the old policy: the connection is
    # dropped so it is cancelled there, and the companion reconnects.
    assert_broadcast_on "action_cable/#{@device.to_gid_param}", { type: "disconnect", reconnect: true }
    pubsub_adapter.clear
    assert_equal true, response.parsed_body.fetch("changed")
    assert_equal 2, response.parsed_body.fetch("grant_revision")
    assert_equal true, @device.reload.policy["residents"].first["desktop"]
    patch path, params: body, headers: bearer(human.raw_token), as: :json
    assert_equal false, response.parsed_body.fetch("changed")
    patch path, params: body.merge(browser: true), headers: bearer(human.raw_token), as: :json
    assert_equal true, response.parsed_body.dig("policy", "residents", 0, "browser")
    patch path, params: body, headers: bearer(human.raw_token), as: :json
    assert_equal false, response.parsed_body.fetch("changed"), "leaving browser out must not turn it off"
    pubsub_adapter.clear
    patch path, params: body, headers: bearer(human.raw_token), as: :json
    assert_no_broadcasts "action_cable/#{@device.to_gid_param}"
    post "/api/v1/companion_devices/#{@device.to_param}/operations",
      params: { operation: "desktop", arguments: { command: "snapshot", app: "Finder", interactive: true } },
      headers: bearer(@key.raw_token), as: :json
    assert_response :accepted
  end

end
