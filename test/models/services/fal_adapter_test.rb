require "test_helper"
require "webmock/minitest"

class Services::FalAdapterTest < ActiveSupport::TestCase

  CHECK_URL = "https://api.fal.ai/v1/models/pricing?endpoint_id=fal-ai/flux/dev".freeze

  setup do
    @adapter = Services::FalAdapter.new(Services::Definition.fetch("fal"))
  end

  def stub_pricing(key:, status: 200, body: { "prices" => [ { "endpoint_id" => "fal-ai/flux/dev", "unit_price" => 0.025 } ] },
                   content_type: "application/json")
    stub_request(:get, CHECK_URL)
      .with(headers: { "Authorization" => "Key #{key}", "Accept" => "application/json" })
      .to_return(status: status, body: body.is_a?(String) ? body : body.to_json, headers: { "Content-Type" => content_type })
  end

  def connect(key = "1234abcd-5678-90ef:secret_part_xyz")
    @adapter.connection_attributes(credentials: { "api_key" => key }, user: users(:user_1))
  end

  test "builds a static credential connection with an 8-char public key_id prefix label" do
    stub_pricing(key: "1234abcd-5678-90ef:secret_part_xyz")

    result = connect(" 1234abcd-5678-90ef:secret_part_xyz ")

    assert_nil result[:external_subject_id]
    assert_nil result[:external_identity]
    assert_equal "fal.ai (1234abcd…)", result[:label]
    assert_equal "api_key", result[:credential_kind]
    assert_equal({ "api_key" => "1234abcd-5678-90ef:secret_part_xyz" }, result[:credential_payload])
    assert_equal "https://api.fal.ai/v1", result.dig(:credential_metadata, "api_base")
    assert_equal "static", result.dig(:credential_metadata, "credential_strategy")
    assert_not_includes result[:label], "secret_part_xyz"
    assert_not_includes result[:credential_metadata].values.join(" "), "secret_part_xyz"
    assert_not_includes result[:credential_fingerprint], "secret_part_xyz"
    assert_not_includes result[:credential_fingerprint], "1234abcd"
  end

  test "uses a plain fal.ai label when key is not formatted as key_id:key_secret" do
    stub_pricing(key: "opaque_fal_secret_token")

    result = connect("opaque_fal_secret_token")

    assert_equal "fal.ai", result[:label]
    assert_not_includes result[:label], "opaque"
  end

  test "refuses a key fal.ai rejects with 401 without echoing provider body" do
    stub_pricing(key: "1234abcd-5678-90ef:secret_part_xyz", status: 401,
                 body: { "detail" => "raw echoed secret_part_xyz" })

    error = assert_raises(Services::FalAdapter::Error) { connect }
    assert_equal "fal.ai rejected this API key (401)", error.message
    assert_no_match "secret_part_xyz", error.message
    assert_no_match "raw echoed", error.message
  end

  test "refuses a key fal.ai rejects with 403 without echoing provider body" do
    stub_pricing(key: "1234abcd-5678-90ef:secret_part_xyz", status: 403,
                 body: { "detail" => "provider forbidden detail" })

    error = assert_raises(Services::FalAdapter::Error) { connect }
    assert_equal "fal.ai rejected this API key (403)", error.message
    assert_no_match "provider forbidden detail", error.message
  end

  test "reports server errors without echoing provider body" do
    stub_pricing(key: "1234abcd-5678-90ef:secret_part_xyz", status: 503,
                 body: "upstream secret_part_xyz failure", content_type: "text/plain")

    error = assert_raises(Services::FalAdapter::Error) { connect }
    assert_equal "fal.ai couldn't check this key (503)", error.message
    assert_no_match "secret_part_xyz", error.message
  end

  test "refuses invalid JSON" do
    stub_pricing(key: "1234abcd-5678-90ef:secret_part_xyz", body: "<html>oops</html>", content_type: "text/html")

    error = assert_raises(Services::FalAdapter::Error) { connect }
    assert_equal "fal.ai returned invalid JSON", error.message
  end

  test "refuses non-object JSON" do
    stub_pricing(key: "1234abcd-5678-90ef:secret_part_xyz", body: [ { "endpoint_id" => "fal-ai/flux/dev" } ])

    error = assert_raises(Services::FalAdapter::Error) { connect }
    assert_equal "fal.ai returned an unexpected response", error.message
  end

  test "reports unreachable host cleanly" do
    stub_request(:get, CHECK_URL).to_timeout

    error = assert_raises(Services::FalAdapter::Error) { connect }
    assert_equal "Could not reach api.fal.ai", error.message
  end

  test "requires a key" do
    error = assert_raises(Services::FalAdapter::Error) { connect("  ") }
    assert_equal "fal.ai API key is required", error.message
  end

  test "revoke succeeds without calling fal.ai" do
    assert_equal true, @adapter.revoke(Object.new)
  end

end
