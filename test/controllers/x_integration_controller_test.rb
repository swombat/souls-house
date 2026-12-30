require "test_helper"
require "webmock/minitest"

class XIntegrationControllerTest < ActionDispatch::IntegrationTest

  setup do
    @account = accounts(:team_account)
    @owner = users(:user_1)
    @member = users(:existing_user)
  end

  test "the page is for the account named in account_id and new connections start with posting off" do
    sign_in(@owner)

    get x_integration_path(account_id: @account.to_param)

    assert_response :success
    props = inertia_props["props"]
    assert_equal @account.to_param, props["account_id"]
    assert props["can_manage"]
    assert_nil props.dig("integration", "app_source")
    assert_not props.dig("integration", "house_app_allowed")
    assert_not props["integration"].key?("daily_post_limit")

    @account.create_x_integration!(enabled: false, client_id: "own-cid", client_secret: "own-secret")
    post x_integration_path(account_id: @account.to_param)
    assert_response :redirect
    assert_match %r{\Ahttps://x\.com/i/oauth2/authorize\?.*client_id=own-cid}, response.location
    assert_not @account.reload.x_integration.enabled?
  end

  test "an account without a site admin cannot connect through the house app" do
    sign_in(@owner)

    with_x_credentials do
      post x_integration_path(account_id: @account.to_param)
    end

    assert_redirected_to x_integration_path(account_id: @account.to_param)
    assert_equal "Add this account's X app before connecting", flash[:alert]
  end

  test "an account with a site admin connects through the house app" do
    @account.memberships.create!(user: users(:site_admin_user), role: "member", confirmed_at: Time.current)
    sign_in(@owner)

    with_x_credentials do
      get x_integration_path(account_id: @account.to_param)
      assert_equal "house", inertia_props.dig("props", "integration", "app_source")

      post x_integration_path(account_id: @account.to_param)
    end

    assert_match %r{client_id=cid}, response.location
  end

  test "an account a site admin granted the house app connects through it" do
    @account.update!(x_posting_house_app: true)
    sign_in(@owner)

    with_x_credentials do
      get x_integration_path(account_id: @account.to_param)
      assert_equal "house", inertia_props.dig("props", "integration", "app_source")
      assert_equal "granted", inertia_props.dig("props", "integration", "house_app_reason")

      post x_integration_path(account_id: @account.to_param)
    end

    assert_match %r{client_id=cid}, response.location
  end

  test "only a site admin grants or withdraws the house X app, and withdrawing disconnects" do
    integration = XIntegration.create!(account: @account, enabled: true,
      access_token: "t", refresh_token: "rt", token_expires_at: 1.hour.from_now)
    sign_in(@owner)
    patch x_posting_house_app_admin_account_path(@account), params: { account: { x_posting_house_app: true } }
    assert_not @account.reload.x_posting_house_app?

    delete logout_path
    sign_in(users(:site_admin_user))
    patch x_posting_house_app_admin_account_path(@account), params: { account: { x_posting_house_app: true } }
    assert @account.reload.x_posting_house_app?
    assert integration.reload.connected?

    patch x_posting_house_app_admin_account_path(@account), params: { account: { x_posting_house_app: false } }
    assert_not @account.reload.x_posting_house_app?
    assert_not integration.reload.connected?
    assert_not integration.enabled?
  end

  test "an admin saves the account's own X app; the secret never comes back to the page" do
    sign_in(@owner)

    put app_x_integration_path(account_id: @account.to_param), params: { x_app: { client_id: "own-cid", client_secret: "own-secret" } }

    assert_redirected_to x_integration_path(account_id: @account.to_param)
    integration = @account.reload.x_integration
    assert_equal "own-cid", integration.client_id
    assert_equal "own-secret", integration.client_secret

    get x_integration_path(account_id: @account.to_param)
    assert_equal "own", inertia_props.dig("props", "integration", "app_source")
    assert_equal "own-cid", inertia_props.dig("props", "integration", "own_client_id")
    assert_not_includes response.body, "own-secret"

    delete app_x_integration_path(account_id: @account.to_param)
    assert_not integration.reload.own_app?
  end

  test "an incomplete X app is refused with a message" do
    sign_in(@owner)

    put app_x_integration_path(account_id: @account.to_param), params: { x_app: { client_id: "own-cid", client_secret: "" } }

    assert_redirected_to x_integration_path(account_id: @account.to_param)
    assert_match "client secret", flash[:alert]
    assert_not @account.reload.x_integration&.own_app?
  end

  test "a callback after the app was replaced keeps no tokens, even with a valid state" do
    @account.create_x_integration!(enabled: false, client_id: "app-a", client_secret: "secret-a")
    sign_in(@owner)
    post x_integration_path(account_id: @account.to_param)
    state = Rack::Utils.parse_query(URI(response.location).query)["state"]

    put app_x_integration_path(account_id: @account.to_param), params: { x_app: { client_id: "app-b", client_secret: "secret-b" } }
    get callback_x_integration_path(state:, code: "code-for-a")

    assert_redirected_to x_integration_path(account_id: @account.to_param)
    assert_match "changed", flash[:alert]
    integration = @account.reload.x_integration
    assert_equal "app-b", integration.client_id
    assert_not integration.connected?
    assert_not_requested :post, "https://api.x.com/2/oauth2/token"
  end

  test "coming back from X connects the handle, with the verifier the page's challenge was made from" do
    state, challenge = start_connecting
    verifier = nil
    stub_request(:post, "https://api.x.com/2/oauth2/token").to_return do |request|
      verifier = Rack::Utils.parse_query(request.body)["code_verifier"]
      { status: 200, body: { access_token: "a", refresh_token: "r", expires_in: 7200, scope: "tweet.write" }.to_json }
    end
    stub_request(:get, "https://api.x.com/2/users/me").to_return(status: 200, body: { data: { username: "handle" } }.to_json)

    get callback_x_integration_path(state:, code: "code")

    assert_redirected_to x_integration_path(account_id: @account.to_param)
    assert_equal "handle", @account.reload.x_integration.x_username
    assert @account.x_integration.connected?
    assert_equal challenge, Base64.urlsafe_encode64(Digest::SHA256.digest(verifier), padding: false)
    get x_integration_path(account_id: @account.to_param)
    assert_equal [ true, false ], inertia_props["props"]["integration"].values_at("connected", "media_scope_granted")

    # The state was for that one return.
    get callback_x_integration_path(state:, code: "again", account_id: @account.to_param)
    assert_equal "Invalid or expired authorization", flash[:alert]
    assert_requested :post, "https://api.x.com/2/oauth2/token", times: 1
  end

  test "a callback with another state, a late one, or a refusal at X never asks for tokens" do
    start_connecting
    get callback_x_integration_path(state: "forged", code: "code")
    assert_equal "Invalid or expired authorization", flash[:alert]

    state, = start_connecting
    travel 11.minutes do
      get callback_x_integration_path(state:, code: "code")
    end
    assert_equal "Invalid or expired authorization", flash[:alert]

    state, = start_connecting
    get callback_x_integration_path(state:, error: "access_denied")
    assert_equal "Authorization was denied", flash[:alert]

    assert_not_requested :post, "https://api.x.com/2/oauth2/token"
    assert_not @account.reload.x_integration.connected?
  end

  test "X not answering, or answering nonsense, is said on the page and keeps nothing" do
    [ ->(stub) { stub.to_timeout }, ->(stub) { stub.to_raise(Errno::ECONNRESET) }, ->(stub) { stub.to_return(status: 200, body: "<html>") } ].each do |answer|
      state, = start_connecting
      answer.call(stub_request(:post, "https://api.x.com/2/oauth2/token"))

      get callback_x_integration_path(state:, code: "code")

      assert_redirected_to x_integration_path(account_id: @account.to_param)
      assert_match(/\AFailed to connect: X.*could not be/, flash[:alert])
      assert_not @account.reload.x_integration.connected?
    end
  end

  test "a connection X accepted stands when it won't then say the handle's name" do
    state, = start_connecting
    stub_request(:post, "https://api.x.com/2/oauth2/token")
      .to_return(status: 200, body: { access_token: "a", refresh_token: "r", expires_in: 7200 }.to_json)
    stub_request(:get, "https://api.x.com/2/users/me").to_timeout

    get callback_x_integration_path(state:, code: "code")

    assert_equal "X/Twitter connected successfully", flash[:notice]
    assert @account.reload.x_integration.connected?
    assert_nil @account.x_integration.x_username
  end

  test "an ordinary member can neither connect nor disconnect; an admin disconnects" do
    integration = @account.create_x_integration!(enabled: false, client_id: "own-cid", client_secret: "own-secret",
      access_token: "t", refresh_token: "r")
    sign_in(@member)
    post x_integration_path(account_id: @account.to_param)
    assert_redirected_to x_integration_path(account_id: @account.to_param)
    delete x_integration_path(account_id: @account.to_param)
    assert integration.reload.connected?

    delete logout_path
    sign_in(@owner)
    delete x_integration_path(account_id: @account.to_param)
    assert_not integration.reload.connected?
  end

  test "the page lists what residents posted and counts posts with an unknown outcome" do
    integration = @account.create_x_integration!(enabled: true, access_token: "t", refresh_token: "r")
    resident = @account.agents.create!(name: "Poster", system_prompt: "Test", runtime: "external")
    integration.tweet_logs.create!(agent: resident, text: "Hello X", status: "posted", tweet_id: "1")
    integration.tweet_logs.create!(agent: resident, text: "Lost", status: "outcome_unknown")
    sign_in(@owner)

    get x_integration_path(account_id: @account.to_param)

    props = inertia_props["props"]
    assert_equal [ [ "Hello X", "Poster" ], [ "Lost", "Poster" ] ], props["recent_posts"].map { it.values_at("text", "resident_name") }.sort
    assert_equal 1, props["integration"]["outcome_unknown_count"]
  end

  test "an ordinary member cannot set or remove the account's X app" do
    integration = @account.create_x_integration!(enabled: false, client_id: "own-cid", client_secret: "own-secret")
    sign_in(@member)

    put app_x_integration_path(account_id: @account.to_param), params: { x_app: { client_id: "theirs", client_secret: "theirs" } }
    delete app_x_integration_path(account_id: @account.to_param)

    assert_equal "own-cid", integration.reload.client_id
    assert integration.own_app?
  end

  test "an ordinary member can see the page but cannot switch posting on" do
    @account.create_x_integration!(enabled: false, access_token: "t", refresh_token: "r")
    sign_in(@member)

    get x_integration_path(account_id: @account.to_param)
    assert_response :success
    assert_not inertia_props.dig("props", "can_manage")

    patch x_integration_path(account_id: @account.to_param), params: { x_integration: { enabled: true } }

    assert_redirected_to x_integration_path(account_id: @account.to_param)
    assert_not @account.x_integration.reload.enabled?
  end

  test "an admin can switch posting on for the named account" do
    @account.create_x_integration!(enabled: false, access_token: "t", refresh_token: "r")
    sign_in(@owner)

    patch x_integration_path(account_id: @account.to_param), params: { x_integration: { enabled: true } }

    assert @account.x_integration.reload.enabled?
  end

  private

  # The Connect click: the state X will send back, and the challenge it was given.
  def start_connecting
    @account.x_integration || @account.create_x_integration!(enabled: false, client_id: "own-cid", client_secret: "own-secret")
    sign_in(@owner)
    post x_integration_path(account_id: @account.to_param)
    Rack::Utils.parse_query(URI(response.location).query).values_at("state", "code_challenge")
  end

  def with_x_credentials(&block)
    credentials = Rails.application.credentials
    original = credentials.method(:dig)
    credentials.stub(:dig, ->(*keys) { keys.first == :x ? { client_id: "cid", client_secret: "csecret" }[keys.last] : original.call(*keys) }, &block)
  end

end
