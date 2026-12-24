require "test_helper"
require "webmock/minitest"

# The provider checks that the verifier sent with the code hashes to the
# challenge sent when the person was redirected. If the two ever differ, or
# the verifier goes missing, nobody can connect.
class Services::PkceTest < ActiveSupport::TestCase

  %w[dropbox google_workspace].each do |provider|
    test "#{provider}: the verifier exchanged matches the challenge the person was sent with" do
      adapter = Services::Definition.fetch(provider).adapter
      attempt = ServiceAuthorizationAttempt.new(pkce_verifier: "a-verifier", requested_scopes: [ "scope" ])
      credentials = Object.new
      credentials.define_singleton_method(:dig) { |*keys| keys.join("-") }
      sent = nil
      stub_request(:post, adapter.class::TOKEN_URL).to_return do |request|
        sent = Rack::Utils.parse_query(request.body)
        { status: 400, body: { error: "invalid_request" }.to_json }
      end

      url = Rails.application.stub(:credentials, credentials) do
        assert_raises(adapter.class::Error) { adapter.exchange_code(code: "c", attempt:, redirect_uri: "https://example.test/cb") }
        adapter.authorization_url(attempt, state: "s", redirect_uri: "https://example.test/cb")
      end
      query = Rack::Utils.parse_query(URI(url).query)

      assert_equal "S256", query["code_challenge_method"]
      assert_equal query["code_challenge"], Base64.urlsafe_encode64(Digest::SHA256.digest(sent.fetch("code_verifier")), padding: false)
    end
  end

end
