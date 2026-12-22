require "test_helper"

class PagesControllerTest < ActionDispatch::IntegrationTest

  test "should get home page without authentication" do
    get root_path
    assert_response :success
    assert_equal "home", inertia_component
  end

  test "should get home page with authentication" do
    user = users(:user_1)
    post login_path, params: { email_address: user.email_address, password: "password123" }

    get root_path
    assert_response :success
    assert_equal "home", inertia_component
  end

  test "home page returns proper inertia response structure" do
    get root_path
    assert_response :success

    assert inertia_props.key?("component")
    assert inertia_props.key?("props")
    assert inertia_props.key?("url")
    assert inertia_props.key?("version")
  end

  test "home page carries the ten latest changelog entries that have a clip" do
    get root_path

    latest = inertia_shared_props["changelog"]
    expected = Changelog.entries.select { |entry| entry[:clip] }.first(10)
    assert_equal expected.map { |entry| entry[:title] }, latest.map { |entry| entry["title"] }
    assert_operator latest.size, :<=, 10
    assert latest.all? { |entry| entry["clip"].present? }
  end

  test "home page carries the cheapest account's price for the from-price under Begin someone" do
    get root_path

    assert_equal "9.99", inertia_shared_props["from_usd"], "Companions with one Small resident, never $0"
  end

  test "home page link previews carry the house film" do
    get root_path

    assert_select "meta[property='og:video'][content$='/hero/film.mp4']"
    assert_select "meta[property='og:video:type'][content='video/mp4']"
    assert_select "meta[property='og:image'][content$='/hero/film.jpg']"
    assert_select "meta[name='twitter:card'][content='player']"
    assert_select "meta[name='twitter:player'][content$='/hero/player.html']"
  end

  test "other pages do not claim the house film as their preview" do
    get privacy_path

    assert_select "meta[property='og:video']", count: 0
  end

  test "should get privacy policy without authentication" do
    get privacy_path

    assert_response :success
    assert_equal "privacy", inertia_component
  end

  test "the charter is public, and says it is a draft" do
    get charter_path

    assert_response :success
    assert_equal "charter", inertia_component
    assert_equal "not adopted", inertia_shared_props.dig("charter", "status")
    assert_equal 8, inertia_shared_props.dig("charter", "clauses").size
  end

  test "a resident can read the charter as plain text, without signing in" do
    get "/charter.md"

    assert_response :success
    assert_equal "text/markdown; charset=utf-8", response.headers["Content-Type"]
    assert_includes response.body, "## 2. The mechanic's exception."
    assert_includes response.body, "Today: The door does not exist."
    assert_includes response.body, "## Operators of this host"
  end

  test "should get features page without authentication" do
    get features_path

    assert_response :success
    assert_equal "features", inertia_component
  end

  test "features page carries only the last two weeks of the changelog" do
    get features_path

    recent = inertia_shared_props["changelog"]
    assert_equal Changelog.recent.map { |entry| entry[:title] }, recent.map { |entry| entry["title"] }
    cutoff = Date.current - Changelog::RECENT_DAYS
    assert recent.all? { |entry| Date.iso8601(entry["date"]) > cutoff }
  end

  test "changelog page carries every entry without authentication" do
    get changelog_path

    assert_response :success
    assert_equal "changelog", inertia_component
    assert_equal Changelog.entries.size, inertia_shared_props["changelog"].size
  end

  test "should get self hosting guide without authentication" do
    get self_host_path

    assert_response :success
    assert_equal "self-host", inertia_component
  end

  test "should get self hosting guide with authentication" do
    user = users(:user_1)
    post login_path, params: { email_address: user.email_address, password: "password123" }

    get self_host_path

    assert_response :success
    assert_equal "self-host", inertia_component
  end

  test "should get technical self hosting guide without authentication" do
    get self_host_technical_path

    assert_response :success
    assert_equal "self-host-technical", inertia_component
  end

  test "should get terms of service without authentication" do
    get terms_path

    assert_response :success
    assert_equal "terms", inertia_component
  end

  test "should get safeguard explanation without authentication" do
    get safeguard_responses_path

    assert_response :success
    assert_equal "safeguard-responses", inertia_component
  end

  test "should handle inertia version conflicts gracefully" do
    get root_path, headers: { "X-Inertia" => true, "X-Inertia-Version" => "wrong-version" }
    assert_response :conflict
    assert_equal "http://www.example.com#{root_path}", @response.headers["X-Inertia-Location"]
  end

  test "the companion page is public and says the Mac download is coming until a signed build is set" do
    get companion_path
    assert_response :success
    assert_equal "companion", inertia_component
    assert_nil inertia_shared_props.dig("site_settings", "companion_mac_download_url")

    Setting.instance.update!(companion_mac_download_url: "https://example.com/companion.zip")
    get companion_path
    assert_equal "https://example.com/companion.zip", inertia_shared_props.dig("site_settings", "companion_mac_download_url")
  end

end
