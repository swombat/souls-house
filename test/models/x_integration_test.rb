require "test_helper"
require "support/vcr_setup"
require "webmock/minitest"

class XIntegrationTest < ActiveSupport::TestCase

  setup do
    @account = accounts(:team_account)
  end

  test "validates uniqueness of account" do
    XIntegration.create!(account: @account, access_token: "t", refresh_token: "rt", token_expires_at: 1.day.from_now)

    duplicate = XIntegration.new(account: @account, access_token: "t2", refresh_token: "rt2")
    assert_not duplicate.valid?
  end

  test "connected? requires access_token and refresh_token" do
    integration = XIntegration.new(account: @account)
    assert_not integration.connected?

    integration.assign_attributes(access_token: "t", refresh_token: "rt")
    assert integration.connected?
  end

  test "disconnect! clears all credentials" do
    integration = XIntegration.create!(
      account: @account,
      access_token: "t", refresh_token: "rt",
      token_expires_at: 1.day.from_now,
      x_username: "bot"
    )

    integration.disconnect!
    integration.reload

    assert_nil integration.access_token
    assert_nil integration.refresh_token
    assert_nil integration.token_expires_at
    assert_nil integration.x_username
    assert_not integration.connected?
  end

  test "enabled scope returns only enabled integrations" do
    XIntegration.create!(account: @account, enabled: true, access_token: "t", refresh_token: "rt")

    assert_equal 1, XIntegration.enabled.count
  end

  test "token_fresh? returns false when expired" do
    integration = XIntegration.new(token_expires_at: 1.minute.from_now)
    assert_not integration.token_fresh?
  end

  test "token_fresh? returns true when well before expiry" do
    integration = XIntegration.new(token_expires_at: 1.hour.from_now)
    assert integration.token_fresh?
  end

  test "an account without a site admin has no X app until it enters its own, and never uses the house app" do
    integration = XIntegration.create!(account: @account)

    with_house_x_app do
      assert_not integration.house_app_allowed?
      assert_nil integration.app_source

      integration.set_own_app!(client_id: " own-cid ", client_secret: "own-secret")
      assert_equal "own", integration.reload.app_source
      assert_equal "own-cid", integration.client_id
    end
  end

  test "an account with a confirmed site admin uses the house app, and its own app when it has one" do
    @account.memberships.create!(user: users(:site_admin_user), role: "member", confirmed_at: Time.current)
    integration = XIntegration.create!(account: @account.reload)

    assert_nil integration.app_source, "no house app configured"
    with_house_x_app do
      assert_equal "house", integration.app_source
      integration.set_own_app!(client_id: "own-cid", client_secret: "own-secret")
      assert_equal "own", integration.app_source
    end
  end

  test "an unconfirmed site admin does not open the house app" do
    @account.memberships.create!(user: users(:site_admin_user), role: "member", confirmed_at: nil)
    integration = XIntegration.create!(account: @account.reload)

    with_house_x_app { assert_nil integration.app_source }
  end

  test "a site admin's grant opens the house app for an account without a site admin" do
    integration = XIntegration.create!(account: @account)

    with_house_x_app do
      assert_nil integration.app_source
      @account.update!(x_posting_house_app: true)
      assert integration.reload.house_app_allowed?
      assert_equal "house", integration.app_source
      assert_equal "granted", integration.house_app_reason
    end
  end

  test "withdrawing the grant disconnects a handle on the house app and invalidates an exchange in flight" do
    @account.update!(x_posting_house_app: true)
    integration = XIntegration.create!(account: @account, enabled: true,
      access_token: "t", refresh_token: "rt", token_expires_at: 1.hour.from_now, x_username: "bot")
    generation = integration.app_generation

    @account.update!(x_posting_house_app: false)
    XIntegration.house_app_access_changed!(@account)

    integration.reload
    assert_not integration.connected?
    assert_not integration.enabled?
    assert_nil integration.x_username
    assert_equal generation + 1, integration.app_generation
  end

  test "withdrawing the grant leaves an account's own app, or an account with a site admin, connected" do
    @account.update!(x_posting_house_app: true)
    own = XIntegration.create!(account: @account, enabled: true, client_id: "cid", client_secret: "sec",
      access_token: "t", refresh_token: "rt", token_expires_at: 1.hour.from_now)

    @account.update!(x_posting_house_app: false)
    XIntegration.house_app_access_changed!(@account)
    assert own.reload.connected?
    assert own.enabled?

    own.destroy!
    @account.memberships.create!(user: users(:site_admin_user), role: "member", confirmed_at: Time.current)
    @account.update!(x_posting_house_app: true)
    house = XIntegration.create!(account: @account.reload, enabled: true,
      access_token: "t", refresh_token: "rt", token_expires_at: 1.hour.from_now)

    @account.update!(x_posting_house_app: false)
    XIntegration.house_app_access_changed!(@account)
    assert house.reload.connected?
    assert_equal "site_admin", house.house_app_reason
  end

  test "the client secret is encrypted at rest" do
    integration = XIntegration.create!(account: @account, client_id: "cid", client_secret: "very-secret")

    raw = XIntegration.connection.select_value("SELECT client_secret FROM x_integrations WHERE id = #{integration.id}")
    assert_not_includes raw, "very-secret"
    assert_equal "very-secret", integration.reload.client_secret
  end

  test "changing or removing the own app disconnects the handle and switches posting off" do
    integration = XIntegration.create!(account: @account, enabled: true, client_id: "cid", client_secret: "sec",
      access_token: "t", refresh_token: "rt", token_expires_at: 1.hour.from_now, x_username: "bot")

    integration.set_own_app!(client_id: "cid", client_secret: "sec")
    assert integration.reload.connected?, "saving the same app changes nothing"

    integration.set_own_app!(client_id: "cid2", client_secret: "sec2")
    integration.reload
    assert_not integration.connected?
    assert_not integration.enabled?
    assert_nil integration.x_username

    integration.update!(access_token: "t", refresh_token: "rt", enabled: true)
    integration.remove_own_app!
    integration.reload
    assert_not integration.connected?
    assert_not integration.enabled?
    assert_not integration.own_app?
  end

  test "both halves of the own app are required" do
    integration = XIntegration.create!(account: @account)

    assert_raises(ArgumentError) { integration.set_own_app!(client_id: "cid", client_secret: " ") }
    assert_not integration.reload.own_app?
  end

  test "token refresh authenticates as the account's own app" do
    integration = XIntegration.create!(account: @account, client_id: "own-cid", client_secret: "own-secret",
      access_token: "old", refresh_token: "rt", token_expires_at: 1.minute.ago)
    stub = stub_request(:post, "https://api.x.com/2/oauth2/token")
      .with(headers: { "Authorization" => "Basic #{Base64.strict_encode64("own-cid:own-secret")}" })
      .to_return(status: 200, body: { access_token: "new", refresh_token: "rt2", expires_in: 7200 }.to_json)

    with_house_x_app { integration.refresh_tokens! }

    assert_requested stub, times: 1
    assert_equal "new", integration.reload.access_token
  end

  test "without an app, refreshing fails without calling X" do
    integration = XIntegration.create!(account: @account, access_token: "old", refresh_token: "rt", token_expires_at: 1.minute.ago)

    with_house_x_app do
      assert_raises(XApi::Error) { integration.refresh_tokens! }
    end
    assert_not_requested :post, "https://api.x.com/2/oauth2/token"
  end

  {
    "replacing the app" => ->(integration) { integration.set_own_app!(client_id: "app-b", client_secret: "secret-b") },
    "removing the app" => ->(integration) { integration.remove_own_app! }
  }.each do |change, act|
    test "#{change} while an OAuth exchange is in flight discards the old app's tokens" do
      integration = XIntegration.create!(account: @account, client_id: "app-a", client_secret: "secret-a")
      generation = integration.app_generation
      stub_request(:post, "https://api.x.com/2/oauth2/token")
        .with(headers: { "Authorization" => "Basic #{Base64.strict_encode64("app-a:secret-a")}" })
        .to_return do
          act.call(XIntegration.find(integration.id))
          { status: 200, body: { access_token: "a-token", refresh_token: "a-refresh", expires_in: 7200 }.to_json }
        end

      assert_raises(XApi::StaleApp) do
        integration.exchange_code!(code: "c", redirect_uri: "https://example.test/cb", code_verifier: "v", app_generation: generation)
      end

      integration.reload
      assert_not integration.connected?
      assert_nil integration.access_token
      assert_not_requested :get, "https://api.x.com/2/users/me"
    end
  end

  test "an exchange started under an earlier app generation never reaches X" do
    integration = XIntegration.create!(account: @account, client_id: "app-a", client_secret: "secret-a")
    started_under = integration.app_generation
    integration.set_own_app!(client_id: "app-b", client_secret: "secret-b")

    assert_raises(XApi::StaleApp) do
      integration.exchange_code!(code: "c", redirect_uri: "https://example.test/cb", code_verifier: "v", app_generation: started_under)
    end
    assert_raises(XApi::StaleApp) do
      integration.exchange_code!(code: "c", redirect_uri: "https://example.test/cb", code_verifier: "v", app_generation: nil)
    end
    assert_not_requested :post, "https://api.x.com/2/oauth2/token"
  end

  test "an exchange for the current app connects and records the handle" do
    integration = XIntegration.create!(account: @account, client_id: "app-a", client_secret: "secret-a")
    stub_request(:post, "https://api.x.com/2/oauth2/token")
      .to_return(status: 200, body: { access_token: "a-token", refresh_token: "a-refresh", expires_in: 7200 }.to_json)
    stub_request(:get, "https://api.x.com/2/users/me")
      .to_return(status: 200, body: { data: { username: "handle_a" } }.to_json)

    integration.exchange_code!(code: "c", redirect_uri: "https://example.test/cb", code_verifier: "v", app_generation: integration.app_generation)

    integration.reload
    assert integration.connected?
    assert_equal "handle_a", integration.x_username
  end

  test "a new grant records the scopes X granted and is a new generation" do
    integration = XIntegration.create!(account: @account, client_id: "app-a", client_secret: "secret-a")
    stub_request(:post, "https://api.x.com/2/oauth2/token").to_return(status: 200, body: {
      access_token: "a-token", refresh_token: "a-refresh", expires_in: 7200,
      scope: "tweet.write tweet.read users.read offline.access media.write"
    }.to_json)
    stub_request(:get, "https://api.x.com/2/users/me").to_return(status: 200, body: { data: { username: "handle_a" } }.to_json)
    before = integration.app_generation

    integration.exchange_code!(code: "c", redirect_uri: "https://example.test/cb", code_verifier: "v", app_generation: before)

    integration.reload
    assert integration.media_scope_granted?
    assert_equal before + 1, integration.app_generation
    assert_equal "handle_a", integration.x_username
  end

  test "the scopes recorded are what X granted, not what the house asked for" do
    integration = XIntegration.create!(account: @account, client_id: "app-a", client_secret: "secret-a")
    stub_request(:post, "https://api.x.com/2/oauth2/token").to_return(status: 200, body: {
      access_token: "a-token", refresh_token: "a-refresh", expires_in: 7200, scope: "tweet.write users.read tweet.read offline.access"
    }.to_json)
    stub_request(:get, "https://api.x.com/2/users/me").to_return(status: 200, body: { data: { username: "h" } }.to_json)

    integration.exchange_code!(code: "c", redirect_uri: "https://example.test/cb", code_verifier: "v", app_generation: integration.app_generation)

    assert_includes XApi::SCOPES, "media.write"
    assert_not integration.reload.media_scope_granted?
  end

  test "X's current name for the media permission, media, counts as granted" do
    integration = XIntegration.create!(account: @account, client_id: "app-a", client_secret: "secret-a")
    stub_request(:post, "https://api.x.com/2/oauth2/token").to_return(status: 200, body: {
      access_token: "a-token", refresh_token: "a-refresh", expires_in: 7200,
      scope: "offline.access tweet.write media users.read tweet.read"
    }.to_json)
    stub_request(:get, "https://api.x.com/2/users/me").to_return(status: 200, body: { data: { username: "h" } }.to_json)

    integration.exchange_code!(code: "c", redirect_uri: "https://example.test/cb", code_verifier: "v", app_generation: integration.app_generation)

    assert integration.reload.media_scope_granted?
    integration.update!(granted_scopes: "tweet.write media.read")
    assert_not integration.media_scope_granted?, "only media or media.write is the upload permission"
  end

  test "a refresh records X's scope answer, keeps the old one when X gives none, and never moves the generation" do
    integration = XIntegration.create!(account: @account, client_id: "own-cid", client_secret: "own-secret",
      access_token: "old", refresh_token: "rt", token_expires_at: 1.minute.ago, granted_scopes: "tweet.write media.write")
    stub_request(:post, "https://api.x.com/2/oauth2/token").to_return(
      { status: 200, body: { access_token: "n1", refresh_token: "rt2", expires_in: 7200 }.to_json },
      { status: 200, body: { access_token: "n2", refresh_token: "rt3", expires_in: 7200, scope: "tweet.write" }.to_json }
    )
    generation = integration.app_generation

    integration.refresh_tokens!
    assert integration.reload.media_scope_granted?
    integration.update!(token_expires_at: 1.minute.ago)
    integration.refresh_tokens!

    assert_not integration.reload.media_scope_granted?
    assert_equal generation, integration.app_generation
  end

  test "a new grant without a refresh token never keeps the previous grant's" do
    integration = XIntegration.create!(account: @account, client_id: "app-a", client_secret: "secret-a",
                                       access_token: "old-token", refresh_token: "old-account-refresh", token_expires_at: 1.hour.from_now)
    stub_request(:post, "https://api.x.com/2/oauth2/token")
      .to_return(status: 200, body: { access_token: "new-token", expires_in: 7200, scope: "tweet.write media.write" }.to_json)
    stub_request(:get, "https://api.x.com/2/users/me").to_return(status: 200, body: { data: { username: "other" } }.to_json)

    generation = integration.app_generation

    assert_raises(XApi::Error) do
      integration.exchange_code!(code: "c", redirect_uri: "https://example.test/cb", code_verifier: "v", app_generation: generation)
    end

    integration.reload
    assert_equal "old-token", integration.access_token
    assert_equal "old-account-refresh", integration.refresh_token
    assert_equal generation, integration.app_generation
    assert_not_requested :get, "https://api.x.com/2/users/me"
  end

  test "disconnecting forgets the granted scopes" do
    integration = XIntegration.create!(account: @account, client_id: "a", client_secret: "s", access_token: "t", refresh_token: "r",
                                       granted_scopes: "tweet.write media.write")

    integration.disconnect!

    assert_nil integration.reload.granted_scopes
  end

  test "every change of app or connection moves the generation on" do
    integration = XIntegration.create!(account: @account, client_id: "a", client_secret: "s", access_token: "t", refresh_token: "r")

    generations = [ integration.app_generation ]
    integration.set_own_app!(client_id: "a", client_secret: "s")
    generations << integration.reload.app_generation
    integration.set_own_app!(client_id: "b", client_secret: "s")
    generations << integration.reload.app_generation
    integration.disconnect!
    generations << integration.reload.app_generation
    integration.remove_own_app!
    generations << integration.reload.app_generation

    assert_equal [ 0, 0, 1, 2, 3 ], generations
  end

  private

  def with_house_x_app(&block)
    credentials = Rails.application.credentials
    original = credentials.method(:dig)
    credentials.stub(:dig, ->(*keys) { keys.first == :x ? { client_id: "house-cid", client_secret: "house-secret" }[keys.last] : original.call(*keys) }, &block)
  end

end
