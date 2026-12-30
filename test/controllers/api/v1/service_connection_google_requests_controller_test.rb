require "test_helper"
require "webmock/minitest"

class Api::V1::ServiceConnectionGoogleRequestsControllerTest < ActionDispatch::IntegrationTest

  FILES = "https://www.googleapis.com/drive/v3/files"
  RECORDING = "01234567-89ab-cdef-0123-456789abcdef"
  PLAYBACK = "https://usercontent.recorder.google.com/download/playback/#{RECORDING}"

  setup do
    @agent = agents(:research_assistant)
    @user = users(:user_1)
    @api_key = ApiKey.generate_for(@user, name: "Google relay", agent: @agent)
    @connection = connect("google_workspace")
    @access = @agent.agent_service_accesses.create!(service_connection: @connection, enabled: true)
  end

  test "the house attaches the token and returns Google's answer without it" do
    stub = stub_request(:get, "#{FILES}?pageSize=2")
      .with(headers: { "Authorization" => "Bearer house-held-token", "Accept" => "application/json" })
      .to_return(status: 200, body: '{"files":[]}', headers: { "Content-Type" => "application/json", "Set-Cookie" => "a=b" })

    relay("GET", "#{FILES}?pageSize=2", "X-Google-Accept" => "application/json")

    assert_response :ok
    assert_requested stub
    assert_equal '{"files":[]}', response.body
    assert_equal "200", response.headers["X-Google-Status"]
    assert_equal "application/json", response.headers["X-Google-Content-Type"]
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_not_includes response.headers.to_h.to_s, "house-held-token"
    assert_nil response.headers["X-Google-Set-Cookie"]
  end

  test "a body goes on byte for byte with Google's content type, and never into the log" do
    body = "--b\r\nContent-Type: text/plain\r\n\r\nprivate words \xFF\r\n--b--".b
    stub = stub_request(:post, "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart")
      .with(body: body, headers: { "Content-Type" => "multipart/related; boundary=b" }).to_return(status: 200, body: "{}")
    log = StringIO.new
    Rails.logger.broadcast_to(extra = ActiveSupport::Logger.new(log))

    relay("POST", "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart", body: body,
      "X-Google-Content-Type" => "multipart/related; boundary=b")

    assert_response :ok
    assert_requested stub
    assert_includes log.string, "ServiceConnectionGoogleRequestsController"
    assert_not_includes log.string, "private words"
  ensure
    Rails.logger.stop_broadcasting_to(extra)
  end

  test "an answer in any language, or not text at all, comes back byte for byte" do
    [ '{"summary":"Café “Núria” 🎄"}', "\xFF\xD8\x00\r\n\xE2" ].each do |answer|
      stub_request(:get, FILES).to_return(status: 200, body: answer.b)

      relay("GET", FILES)

      assert_response :ok
      assert_equal answer.b, response.body.b
    end
  end

  test "Google's own refusal comes back as Google's, not the house's" do
    stub_request(:get, "#{FILES}/gone").to_return(status: 404, body: '{"error":{"code":404}}')

    relay("GET", "#{FILES}/gone")

    assert_response :ok
    assert_equal "404", response.headers["X-Google-Status"]
  end

  test "nothing but the products we offer can be reached" do
    [
      "https://www.googleapis.com/oauth2/v3/tokeninfo",
      "https://www.googleapis.com/drive/../oauth2/v3/tokeninfo",
      "https://www.googleapis.com/drive/%2e%2e/oauth2/v3/tokeninfo",
      "https://www.googleapis.com/drive%2f..%2foauth2/v3/tokeninfo",
      "https://www.googleapis.com@evil.example/drive/v3/files",
      "https://x@www.googleapis.com/drive/v3/files",
      "https://www.googleapis.com:8443/drive/v3/files",
      "https://www.googleapis.com.evil.example/drive/v3/files",
      "http://www.googleapis.com/drive/v3/files",
      "https://storage.googleapis.com/drive/v3/files",
      "https://www.googleapis.com/drivelike/v3/files",
      "https://docs.googleapis.com/v1/documentsearch",
      "https://gmail.googleapis.com/batch/gmail/v1",
      "https://www.googleapis.com/batch/drive/v3",
      "https://usercontent.recorder.google.com/download/playback",
      "https://usercontent.recorder.google.com/download/playback/1",
      "https://usercontent.recorder.google.com/download/other/#{RECORDING}",
      "https://recorder.google.com/download/playback/#{RECORDING}",
      "#{PLAYBACK}?a=b", "#{PLAYBACK}/more", "#{PLAYBACK}\nx",
      "file:///etc/passwd", "not a url", ""
    ].each do |url|
      relay("GET", url)
      assert_response :forbidden, url
    end
    relay("CONNECT", FILES)
    assert_response :forbidden
    assert_not_requested :any, /.*/
  end

  test "a product's own address, a file under it, and a sheet's action are all reachable" do
    %w[https://docs.googleapis.com/v1/documents https://docs.googleapis.com/v1/documents/1
      https://sheets.googleapis.com/v4/spreadsheets/1/values/A1:B2:append].each do |url|
      assert_equal url, Services::GoogleRelay.target(url).to_s
    end
  end

  test "one recording's audio can be read, and nothing else done to it" do
    stub = stub_request(:get, PLAYBACK).with(headers: { "Range" => "bytes=0-" })
      .to_return(status: 206, body: "abc", headers: { "Content-Range" => "bytes 0-2/3" })

    relay("GET", PLAYBACK, "X-Google-Range" => "bytes=0-")
    assert_requested stub
    assert_equal "bytes 0-2/3", response.headers["X-Google-Content-Range"]

    %w[POST PUT PATCH DELETE].each do |http_method|
      relay(http_method, PLAYBACK)
      assert_response :forbidden
    end
  end

  test "error reports leave out the address, which can carry someone's search words" do
    assert_includes Honeybadger.config.params_filters, "HTTP_X_GOOGLE_URL"
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    assert_equal "[FILTERED]", filter.filter("HTTP_X_GOOGLE_URL" => "x")["HTTP_X_GOOGLE_URL"]
  end

  test "a redirect is handed back, not followed" do
    stub_request(:get, "#{FILES}/1").to_return(status: 302, headers: { "Location" => "https://evil.example/" })

    relay("GET", "#{FILES}/1")

    assert_equal "302", response.headers["X-Google-Status"]
    assert_not_requested :any, "https://evil.example/"
  end

  test "an answer over the limit is refused" do
    stub_request(:get, "#{FILES}/big").to_return(status: 200, body: "x" * 20)

    stub_const(Services::GoogleRelay, :MAX_RESPONSE_BYTES, 10) { relay("GET", "#{FILES}/big") }

    assert_response :content_too_large
  end

  test "a lost connection says a change may still have happened" do
    stub_request(:post, "https://gmail.googleapis.com/gmail/v1/users/me/messages/send").to_timeout

    relay("POST", "https://gmail.googleapis.com/gmail/v1/users/me/messages/send", body: "{}")

    assert_response :bad_gateway
    assert_includes response.parsed_body["error"], "check whether it happened"
  end

  test "only a resident with access, on a connected Google connection" do
    user_key = ApiKey.generate_for(@user, name: "Person", account: @agent.account)
    relay("GET", FILES, key: user_key)
    assert_response :forbidden

    other = connect("oura")
    @agent.agent_service_accesses.create!(service_connection: other, enabled: true)
    relay("GET", FILES, connection: other)
    assert_response :not_found

    @connection.update!(status: "reauthorizing")
    relay("GET", FILES)
    assert_response :conflict
    assert_equal "provider_reauth_required", response.parsed_body["error"]

    @connection.update!(status: "connected")
    @access.update!(enabled: false)
    relay("GET", FILES)
    assert_response :not_found
    assert_not_requested :any, /.*/
  end

  test "a body Rails would parse and log is turned away" do
    post api_v1_service_connection_google_request_url(@connection.public_id), params: "{}",
      headers: headers_for("POST", FILES).merge("Content-Type" => "application/json")

    assert_response :unsupported_media_type
  end

  private

  def connect(provider)
    @agent.account.service_connections.create!(
      connected_by_user: @user, provider: provider, external_subject_id: "#{provider}-1",
      management_scope: "personal", credential_kind: "oauth2",
      credential_payload_hash: { "access_token" => "house-held-token", "refresh_token" => "private-refresh",
                                 "expires_at" => 2.days.from_now.utc.iso8601 },
      credential_metadata: { "credential_strategy" => "refresh_broker" }
    )
  end

  def headers_for(http_method, url, key: @api_key)
    { "Authorization" => "Bearer #{key.raw_token}", "Content-Type" => "application/octet-stream",
      "X-Google-Method" => http_method, "X-Google-Url" => url }
  end

  def relay(http_method, url, body: "", key: @api_key, connection: @connection, **headers)
    post api_v1_service_connection_google_request_url(connection.public_id), params: body,
      headers: headers_for(http_method, url, key: key).merge(headers.transform_keys(&:to_s))
  end

end
