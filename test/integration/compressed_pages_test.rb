require "test_helper"

# Public pages are gzipped only when the response holds nothing private
# (CompressedWhenPublic says why). Most of this file is what must not be.
class CompressedPagesTest < ActionDispatch::IntegrationTest

  BROWSER = { "Accept-Encoding" => "gzip, deflate, br, zstd" }.freeze
  PAGE_CONTROLLERS = [ PagesController, DecisionsController, ToolShedController, ContactsController ].freeze

  test "a signed-out browser gets the public pages, the feed and the sitemap gzipped, and the same words inside" do
    %w[/ /features /changelog /pricing /contact /decisions /tool-shed /charter.md /changelog.atom /sitemap.xml /robots.txt].each do |path|
      get path, headers: BROWSER
      assert_response :success
      assert_equal "gzip", response.headers["content-encoding"], path
      assert_equal 1, vary.count("accept-encoding"), path
    end

    get "/changelog.atom"
    plain = response.body
    get "/changelog.atom", headers: BROWSER
    assert_equal plain, unzipped
    get "/changelog", headers: BROWSER
    assert_operator response.body.bytesize, :<, unzipped.bytesize / 2
    assert_includes unzipped, ERB::Util.html_escape(Changelog.entries.first[:title])
  end

  test "a client that doesn't ask for gzip gets the plain page, marked as varying beside Inertia's own Vary" do
    get "/changelog", headers: { "Accept-Encoding" => "identity" }

    assert_plain
    assert_includes vary, "accept-encoding"
    assert_includes vary, "x-inertia"
  end

  test "the feed still answers 304 to a reader that has the gzipped copy" do
    get "/changelog.atom", headers: BROWSER
    get "/changelog.atom", headers: BROWSER.merge("If-None-Match" => response.headers["etag"])

    assert_response :not_modified
    assert_plain
    assert_empty response.body
    assert_equal 1, vary.count("accept-encoding")
  end

  test "the feed, sitemap and robots say they vary by encoding even when a signed-in reader gets them plain" do
    sign_in users(:user_1)

    %w[/changelog.atom /sitemap.xml /robots.txt].each do |path|
      get path, headers: BROWSER
      assert_response :success
      assert_plain
      assert_includes response.headers["cache-control"], "public", path
      assert_equal 1, vary.count("accept-encoding"), path
    end
  end

  test "deciding doesn't start a session for the sitemap, which shared caches keep" do
    get "/sitemap.xml", headers: BROWSER

    assert_nil response.headers["set-cookie"]
    assert_includes response.headers["cache-control"], "public"
  end

  test "an Inertia visit to a public page is gzipped too, signed out" do
    get "/changelog", headers: inertia_headers

    assert_equal "gzip", response.headers["content-encoding"]
    assert_equal "changelog", JSON.parse(unzipped)["component"]
    assert_includes vary, "accept-encoding"
    assert_includes vary, "x-inertia"
  end

  test "someone signed in gets the same public pages uncompressed, because their account is in them" do
    user = users(:user_1)
    sign_in user

    get "/changelog", headers: BROWSER
    assert_response :success
    assert_plain
    assert_includes response.body, user.email_address

    get "/changelog", headers: inertia_headers
    assert_response :success
    assert_plain
    assert_equal user.email_address, JSON.parse(response.body).dig("props", "user", "email_address")
  end

  test "an API answer is never compressed" do
    get "/api/v1/conversations", headers: BROWSER.merge("Authorization" => "Bearer #{ApiKey.generate_for(users(:user_1), name: "gzip").raw_token}")

    assert_response :success
    assert_plain
  end

  test "errors waiting from a failed sign-up keep the next public page uncompressed, once" do
    post "/signup", params: { email_address: "not-an-address" }
    assert_response :redirect

    get "/changelog", headers: BROWSER
    assert_response :success
    assert_plain
    assert_predicate inertia_shared_props["errors"], :present?

    get "/changelog", headers: BROWSER
    assert_equal "gzip", response.headers["content-encoding"]
  end

  test "a flash waiting for a signed-out visitor keeps the next public page uncompressed, once" do
    Setting.instance.update!(contact_email: nil)
    post "/contact", params: { contact: { message: "Hello" } }
    assert_redirected_to "/contact"
    assert_nil session[:inertia_errors]

    get "/changelog", headers: BROWSER
    assert_response :success
    assert_plain
    assert_predicate inertia_shared_props["flash"], :present?

    get "/changelog", headers: BROWSER
    assert_equal "gzip", response.headers["content-encoding"]
  end

  test "a return-to address in the session stays out of the page" do
    get "/accounts/return-to-marker"
    assert_equal "http://www.example.com/accounts/return-to-marker", session[:return_to_after_authenticating]

    get "/changelog", headers: BROWSER
    assert_equal "gzip", response.headers["content-encoding"]
    assert_not_includes unzipped, "return-to-marker"
  end

  test "what somebody typed in the contact form comes back uncompressed" do
    Setting.instance.update!(contact_email: "house@example.com")
    post "/contact", params: { contact: { name: "Typed name", email: "not-an-address", message: "" } }, headers: BROWSER

    assert_response :unprocessable_entity
    assert_plain
    assert_includes response.body, "Typed name"
  end

  # Compression leaks a secret that stays the same while an attacker asks again.
  test "the CSRF token in the page is masked afresh in every response" do
    with_forgery_protection do
      tokens = Array.new(2) do
        get "/changelog"
        css_select("meta[name='csrf-token']").first["content"]
      end
      assert_predicate tokens.first, :present?
      assert_not_equal(*tokens)
    end
  end

  # A new key here is sent to every signed-out visitor inside a compressed
  # page. If it's private to the visitor and the same on every request, either
  # leave it out or add it to CompressedWhenPublic#nothing_private?.
  test "what every page shares with a signed-out visitor is this list and nothing else" do
    get "/privacy"

    assert_equal %w[billing_numbers errors flash native_app site_settings theme_preference], inertia_shared_props.keys.sort
  end

  test "only the public-page controllers and the sitemap can be compressed" do
    Rails.application.eager_load!
    included = ApplicationController.descendants.select { |controller| controller.include?(CompressedWhenPublic) }

    assert_equal (PAGE_CONTROLLERS + [ SitemapsController ]).map(&:name).sort, included.map(&:name).sort
    assert_equal PublicPages::CONTROLLERS.sort, PAGE_CONTROLLERS.map(&:controller_path).sort
  end

  private

  def inertia_headers
    BROWSER.merge("X-Inertia" => "true", "X-Inertia-Version" => InertiaRails.configuration.version)
  end

  def vary = response.headers["vary"].to_s.downcase.split(/,\s*/)

  def assert_plain = assert_nil(response.headers["content-encoding"])

  def unzipped = ActiveSupport::Gzip.decompress(response.body).force_encoding(Encoding::UTF_8)

  def with_forgery_protection
    was = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    yield
  ensure
    ActionController::Base.allow_forgery_protection = was
  end

end
