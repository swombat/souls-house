require "test_helper"
require "webmock/minitest"

class HetznerCloudClientTest < ActiveSupport::TestCase

  API = "https://api.hetzner.cloud/v1".freeze

  setup do
    WebMock.disable_net_connect!
    @client = HetznerCloudClient.new(token: "synthetic-token", allowed_server_types: %w[cx23 cx33], allowed_locations: %w[nbg1])
  end

  def server_json(id: 42, labels: { "souls-house/managed" => "true", "souls-house/placement" => "p-7" }, status: "running")
    {
      "id" => id, "name" => "resident-p-7", "status" => status,
      "server_type" => { "name" => "cx23" },
      "datacenter" => { "location" => { "name" => "nbg1" } },
      "public_net" => { "ipv4" => { "ip" => "203.0.113.4" }, "ipv6" => { "ip" => "2001:db8::/64" } },
      "labels" => labels
    }
  end

  def create!(**overrides)
    @client.create_server(**{ name: "resident-p-7", placement_id: "p-7", server_type: "cx23", location: "nbg1",
                              image: "debian-13", ssh_keys: ["house-runner"] }.merge(overrides))
  end

  test "creates a labelled server and never returns the root password" do
    stub = stub_request(:post, "#{API}/servers")
      .with(headers: { "Authorization" => "Bearer synthetic-token" }) do |request|
        body = JSON.parse(request.body)
        body["server_type"] == "cx23" && body["ssh_keys"] == ["house-runner"] &&
          body["labels"] == { "souls-house/managed" => "true", "souls-house/placement" => "p-7" }
      end
      .to_return(status: 201, body: { server: server_json(status: "initializing"), action: {}, root_password: "leak-me" }.to_json)

    server = create!

    assert_requested stub
    assert_equal 42, server.id
    assert_equal "initializing", server.status
    assert_equal "203.0.113.4", server.ipv4
    assert server.managed?
    assert_not_includes server.inspect, "leak-me"
    assert_equal %i[id name status server_type location image_id ipv4 ipv6 labels], HetznerCloudClient::Server.members
  end

  test "refuses unconfigured, off-allowlist and keyless creates before any request" do
    unconfigured = HetznerCloudClient.new(token: nil, allowed_server_types: %w[cx23], allowed_locations: %w[nbg1])
    assert_raises(HetznerCloudClient::NotConfigured) do
      unconfigured.create_server(name: "r", placement_id: "p", server_type: "cx23", location: "nbg1", image: "debian-13", ssh_keys: ["k"])
    end
    assert_raises(HetznerCloudClient::Refused) { create!(server_type: "ccx63") }
    assert_raises(HetznerCloudClient::Refused) { create!(location: "ash") }
    assert_raises(HetznerCloudClient::Refused) { create!(ssh_keys: []) }
    assert_raises(HetznerCloudClient::Refused) { create!(placement_id: nil) }
    assert_not_requested :any, /api\.hetzner\.cloud/
  end

  # YXDKkY: Hetzner's real reply to Miriam's order on 7 Dec. The code alone
  # said "resource_limit_exceeded"; only the details said which limit.
  PRIMARY_IP_REFUSAL = { error: { code: "resource_limit_exceeded", message: "Primary IP limit exceeded",
                                  details: { limits: [ { name: "primary_ip_limit" } ] } } }.freeze
  SENTINEL = "sentinel-7f3a".freeze

  test "a limit refusal keeps the recognised limit's name and nothing of Hetzner's text" do
    stub_request(:post, "#{API}/servers").to_return(status: 403, body: PRIMARY_IP_REFUSAL.to_json)

    error = assert_raises(HetznerCloudClient::CapacityUnavailable) { create! }

    assert_equal "resource_limit_exceeded", error.code
    assert_equal [ "primary_ip_limit" ], error.limit_names
    assert_equal "Hetzner Cloud resource_limit_exceeded (HTTP 403)", error.message
  end

  test "unknown, malformed or misplaced limits are dropped" do
    stub_request(:post, "#{API}/servers")
      .to_return(status: 403, body: { error: { code: "resource_limit_exceeded", message: "x",
                                               details: { limits: [ "primary_ip_limit", { name: "server_limit" }, { name: 7 }, { name: "primary_ip_limit" } ] } } }.to_json).then
      .to_return(status: 403, body: { error: { code: "resource_limit_exceeded", message: "x", details: { limits: "primary_ip_limit" } } }.to_json).then
      .to_return(status: 412, body: { error: { code: "resource_unavailable", message: "x", details: { limits: [ { name: "primary_ip_limit" } ] } } }.to_json)

    assert_equal [ "primary_ip_limit" ], assert_raises(HetznerCloudClient::CapacityUnavailable) { create! }.limit_names
    assert_empty assert_raises(HetznerCloudClient::CapacityUnavailable) { create! }.limit_names
    assert_empty assert_raises(HetznerCloudClient::CapacityUnavailable) { create! }.limit_names
  end

  test "a server-side failure names no limit, whatever its body says" do
    stub_request(:get, "#{API}/servers/42").to_return(status: 503, body: PRIMARY_IP_REFUSAL.to_json)

    error = assert_raises(HetznerCloudClient::Error) { @client.find_server(42) }

    assert_not_kind_of HetznerCloudClient::CapacityUnavailable, error
    assert_empty error.limit_names
  end

  test "nothing a capacity refusal says reaches the error, even beside a recognised limit" do
    stub_request(:post, "#{API}/servers").to_return(status: 403, body: { error: {
      code: "resource_limit_exceeded", message: "Primary IP limit exceeded #{SENTINEL}",
      details: { limits: [ { name: "primary_ip_limit", note: SENTINEL }, { name: SENTINEL } ], echo: SENTINEL } } }.to_json)

    error = assert_raises(HetznerCloudClient::CapacityUnavailable) { create!(user_data: SENTINEL) }

    assert_equal [ "primary_ip_limit" ], error.limit_names
    held = [ error.message ] + error.instance_variables.map { error.instance_variable_get(_1).inspect }
    held.each { assert_not_includes _1, SENTINEL }
  end

  test "a create that times out is reported as outcome unknown, not retried" do
    stub = stub_request(:post, "#{API}/servers").to_timeout

    error = assert_raises(HetznerCloudClient::CreateOutcomeUnknown) { create! }

    assert_requested stub, times: 1
    assert_not error.retryable?
  end

  test "a create that fails server-side is outcome unknown and not retryable" do
    stub_request(:post, "#{API}/servers").to_return(status: 503, body: { error: { code: "unavailable", message: "busy" } }.to_json)

    error = assert_raises(HetznerCloudClient::CreateOutcomeUnknown) { create! }

    assert_equal 503, error.status
    assert_not error.retryable?
  end

  test "a dropped connection or a malformed success on create is outcome unknown" do
    stub_request(:post, "#{API}/servers").to_raise(EOFError).then
      .to_return({ status: 201, body: {}.to_json },
                 { status: 201, body: { server: nil }.to_json },
                 { status: 201, body: { server: { name: "no-id" } }.to_json },
                 { status: 201, body: { server: { id: 0 } }.to_json },
                 { status: 201, body: { server: { id: 42, server_type: "malformed" } }.to_json },
                 { status: 201, body: { server: { id: 42, public_net: { ipv4: "malformed" } } }.to_json },
                 { status: 201, body: "not json" })

    8.times { assert_raises(HetznerCloudClient::CreateOutcomeUnknown) { create! } }
  end

  test "classifies stock, name collision and rate limit errors" do
    stub_request(:post, "#{API}/servers").to_return(
      { status: 412, body: { error: { code: "resource_unavailable", message: "no stock" } }.to_json },
      { status: 409, body: { error: { code: "uniqueness_error", message: "name taken" } }.to_json },
      { status: 429, body: { error: { code: "rate_limit_exceeded", message: "slow down" } }.to_json }
    )

    assert_raises(HetznerCloudClient::CapacityUnavailable) { create! }
    assert_raises(HetznerCloudClient::NameTaken) { create! }
    limited = assert_raises(HetznerCloudClient::Error) { create! }
    assert limited.retryable?
    assert_equal 429, limited.status
  end

  test "errors carry the code and status, not the token or upstream message" do
    stub_request(:get, "#{API}/servers/42")
      .to_return(status: 401, body: { error: { code: "unauthorized", message: "token synthetic-token rejected" } }.to_json)

    error = assert_raises(HetznerCloudClient::Error) { @client.find_server(42) }

    assert_equal "Hetzner Cloud unauthorized (HTTP 401)", error.message
  end

  test "find returns nil for a missing server and finds by placement label" do
    stub_request(:get, "#{API}/servers/9").to_return(status: 404, body: { error: { code: "not_found", message: "nope" } }.to_json)
    stub_request(:get, "#{API}/servers")
      .with(query: { label_selector: "souls-house/managed=true,souls-house/placement=p-7", page: "1", per_page: "50" })
      .to_return(status: 200, body: page_body([ server_json ], page: 1, next_page: nil, last_page: 1, total: 1))

    assert_nil @client.find_server(9)
    assert_equal [42], @client.find_by_placement("p-7").map(&:id)
  end

  test "delete reports acceptance, not completion, and is safe to repeat" do
    stub_request(:get, "#{API}/servers/42").to_return(
      { status: 200, body: { server: server_json }.to_json },
      { status: 404, body: { error: { code: "not_found", message: "gone" } }.to_json }
    )
    delete = stub_request(:delete, "#{API}/servers/42").to_return(status: 200, body: { action: { id: 77, status: "running" } }.to_json)

    accepted = @client.delete_server(42, placement_id: "p-7")

    assert_equal HetznerCloudClient::DeleteAccepted.new(server_id: 42, action_id: 77, action_status: "running"), accepted
    assert_equal :already_absent, @client.delete_server(42, placement_id: "p-7")
    assert_requested delete, times: 1
  end

  test "delete refuses a server the house did not create" do
    stub_request(:get, "#{API}/servers/42").to_return(status: 200, body: { server: server_json(labels: { "role" => "mail" }) }.to_json)

    assert_raises(HetznerCloudClient::Refused) { @client.delete_server(42, placement_id: "p-7") }
    assert_not_requested :delete, /api\.hetzner\.cloud/
  end

  test "delete refuses another resident's managed server" do
    other = { "souls-house/managed" => "true", "souls-house/placement" => "p-8" }
    stub_request(:get, "#{API}/servers/42").to_return(status: 200, body: { server: server_json(labels: other) }.to_json)

    assert_raises(HetznerCloudClient::Refused) { @client.delete_server(42, placement_id: "p-7") }
    assert_raises(HetznerCloudClient::Refused) { @client.delete_server(42, placement_id: nil) }
    assert_not_requested :delete, /api\.hetzner\.cloud/
  end

  test "delete refuses when the returned server is not the one requested" do
    stub_request(:get, "#{API}/servers/42").to_return(status: 200, body: { server: server_json(id: 43) }.to_json)

    assert_raises(HetznerCloudClient::Refused) { @client.delete_server(42, placement_id: "p-7") }
    assert_not_requested :delete, /api\.hetzner\.cloud/
  end

  OPERATION_SELECTOR = "souls-house/managed=true,souls-house/operation=cpo-1".freeze

  def page_body(servers, page:, next_page:, last_page: next_page || page, total: nil, per_page: 50)
    total ||= servers.size
    { servers:, meta: { pagination: { page:, per_page:, previous_page: nil, next_page:, last_page:, total_entries: total } } }.to_json
  end

  def actions_body(actions, next_page: nil, last_page: 1, total: actions.size)
    { actions:, meta: { pagination: { page: 1, per_page: 50, previous_page: nil, next_page:, last_page:, total_entries: total } } }.to_json
  end

  def fifty(start)
    (start...(start + 50)).map { |id| server_json(id:) }
  end

  test "operation discovery reads every page" do
    stub_request(:get, "#{API}/servers").with(query: { label_selector: OPERATION_SELECTOR, page: "1", per_page: "50" })
      .to_return(status: 200, body: page_body(fifty(1), page: 1, next_page: 2, last_page: 2, total: 51))
    stub_request(:get, "#{API}/servers").with(query: { label_selector: OPERATION_SELECTOR, page: "2", per_page: "50" })
      .to_return(status: 200, body: page_body([ server_json(id: 51) ], page: 2, next_page: nil, last_page: 2, total: 51))

    assert_equal (1..51).to_a, @client.find_by_operation("cpo-1").map(&:id)
  end

  test "a missing page, missing pagination or skipped page is an incomplete listing, never a short answer" do
    stub_request(:get, "#{API}/servers").with(query: hash_including(page: "1"))
      .to_return(status: 200, body: page_body(fifty(1), page: 1, next_page: 2, last_page: 2, total: 51))
    stub_request(:get, "#{API}/servers").with(query: hash_including(page: "2")).to_return(status: 503, body: "{}")
    error = assert_raises(HetznerCloudClient::Error) { @client.find_by_operation("cpo-1") }
    assert error.retryable?

    WebMock.reset!
    stub_request(:get, "#{API}/servers").with(query: hash_including(page: "1"))
      .to_return(status: 200, body: { servers: [ server_json ] }.to_json)
    assert_raises(HetznerCloudClient::IncompleteListing) { @client.find_by_operation("cpo-1") }

    WebMock.reset!
    stub_request(:get, "#{API}/servers").with(query: hash_including(page: "1"))
      .to_return(status: 200, body: page_body(fifty(1), page: 1, next_page: 3, last_page: 3, total: 120))
    assert_raises(HetznerCloudClient::IncompleteListing) { @client.find_by_operation("cpo-1") }

    WebMock.reset!
    stub_request(:get, "#{API}/servers").with(query: hash_including(page: "1"))
      .to_return(status: 200, body: page_body([ { "name" => "no id" } ], page: 1, next_page: nil))
    assert_raises(HetznerCloudClient::IncompleteListing) { @client.find_by_operation("cpo-1") }

    # Mira's reproduction: an empty "last" page that says there are 51.
    WebMock.reset!
    stub_request(:get, "#{API}/servers").with(query: hash_including(page: "1"))
      .to_return(status: 200, body: page_body([], page: 1, next_page: nil, last_page: 2, total: 51))
    assert_raises(HetznerCloudClient::IncompleteListing) { @client.find_by_operation("cpo-1") }

    # next_page missing entirely, rather than null.
    WebMock.reset!
    stub_request(:get, "#{API}/servers").with(query: hash_including(page: "1"))
      .to_return(status: 200, body: { servers: [], meta: { pagination: { page: 1, per_page: 50, last_page: 1, total_entries: 0 } } }.to_json)
    assert_raises(HetznerCloudClient::IncompleteListing) { @client.find_by_operation("cpo-1") }

    # A short page that claims a next page.
    WebMock.reset!
    stub_request(:get, "#{API}/servers").with(query: hash_including(page: "1"))
      .to_return(status: 200, body: page_body([ server_json ], page: 1, next_page: 2, last_page: 2, total: 2))
    assert_raises(HetznerCloudClient::IncompleteListing) { @client.find_by_operation("cpo-1") }

    # And the honest empty answer is accepted.
    WebMock.reset!
    stub_request(:get, "#{API}/servers").with(query: hash_including(page: "1"))
      .to_return(status: 200, body: page_body([], page: 1, next_page: nil, last_page: 1, total: 0))
    assert_equal [], @client.find_by_operation("cpo-1")
  end

  test "a server-side failure is never read as absent, and a 408 create is unknown" do
    stub_request(:get, "#{API}/servers/9").to_return(status: 503, body: { error: { code: "not_found" } }.to_json)
    error = assert_raises(HetznerCloudClient::Error) { @client.find_server(9) }
    assert_not_kind_of HetznerCloudClient::NotFound, error
    assert error.retryable?

    stub_request(:get, "#{API}/servers/10").to_return(status: 500, body: { error: { code: "resource_unavailable" } }.to_json)
    error = assert_raises(HetznerCloudClient::Error) { @client.find_server(10) }
    assert_equal HetznerCloudClient::Error, error.class

    stub_request(:post, "#{API}/servers").to_return(status: 408, body: "{}")
    assert_raises(HetznerCloudClient::CreateOutcomeUnknown) { create! }

    stub_request(:post, "#{API}/servers").to_return(status: 503, body: { error: { code: "resource_unavailable" } }.to_json)
    assert_raises(HetznerCloudClient::CreateOutcomeUnknown) { create! }
  end

  test "an action reply about a different action is an error, not a substitute" do
    stub_request(:get, "#{API}/actions/77").to_return(status: 200,
      body: { action: { id: 78, command: "create_server", status: "success" } }.to_json)
    error = assert_raises(HetznerCloudClient::Error) { @client.find_action(77) }
    assert_equal "mismatched_action", error.code
  end

  test "recovers a server's create actions only from a complete listing" do
    stub_request(:get, "#{API}/servers/42/actions").with(query: { command: "create_server", per_page: "50" })
      .to_return(status: 200, body: actions_body([ { id: 88, command: "create_server", status: "success" } ]))
    assert_equal [ 88 ], @client.create_actions_for(42).map(&:id)

    {
      "no pagination" => { actions: [] }.to_json,
      "next_page missing" => { actions: [], meta: { pagination: { page: 1, per_page: 50, last_page: 1, total_entries: 0 } } }.to_json,
      # Mira's case for the server listing, repeated for actions.
      "empty page claiming more" => actions_body([], last_page: 2, total: 1),
      "more pages" => actions_body([ { id: 88, command: "create_server", status: "success" } ], next_page: 2, last_page: 2, total: 2)
    }.each do |name, body|
      WebMock.reset!
      stub_request(:get, "#{API}/servers/42/actions").with(query: hash_including(command: "create_server"))
        .to_return(status: 200, body:)
      assert_raises(HetznerCloudClient::IncompleteListing, name) { @client.create_actions_for(42) }
    end
  end

  test "create reports the boot action and the image, and reads actions" do
    stub_request(:post, "#{API}/servers").to_return(status: 201,
      body: { server: server_json.merge("image" => { "id" => 161_547_269 }), action: { id: 77, status: "running" } }.to_json)
    stub_request(:get, "#{API}/actions/77").to_return(status: 200,
      body: { action: { id: 77, command: "create_server", status: "error", error: { code: "action_failed", message: "x" } } }.to_json)
    stub_request(:get, "#{API}/actions/78").to_return(status: 404, body: { error: { code: "not_found" } }.to_json)

    created = @client.create_server_with_action(name: "resident-p-7", placement_id: "p-7", server_type: "cx23", location: "nbg1",
      image: 161_547_269, ssh_keys: [ 101 ], labels: { "souls-house/operation" => "cpo-1" })

    assert_equal 77, created.action_id
    assert_equal 161_547_269, created.server.image_id
    action = @client.find_action(77)
    assert_equal %w[error action_failed], [ action.status, action.error_code ]
    assert_nil @client.find_action(78)
  end

  test "reboot asks for the soft reboot, and only for a server this house manages" do
    stub_request(:get, "#{API}/servers/42").to_return(status: 200, body: { server: server_json }.to_json)
    reboot = stub_request(:post, "#{API}/servers/42/actions/reboot").to_return(status: 201,
      body: { action: { id: 91, command: "reboot_server", status: "running" } }.to_json)
    assert_equal 91, @client.reboot_server(42).id
    assert_requested reboot

    stub_request(:get, "#{API}/servers/43").to_return(status: 200, body: { server: server_json(id: 43, labels: {}) }.to_json)
    assert_raises(HetznerCloudClient::Refused) { @client.reboot_server(43) }
    assert_not_requested :post, %r{/servers/43/}
  end

  test "server_cpu averages the metric points and is nil without any" do
    stub_request(:get, %r{#{API}/servers/42/metrics\?.*type=cpu})
      .to_return(status: 200, body: { metrics: { time_series: { cpu: { values: [ [ 1, "10" ], [ 2, "30" ], [ 3, "x" ] ] } } } }.to_json)
    assert_equal 20.0, @client.server_cpu(42, start: 5.minutes.ago, finish: Time.current)

    stub_request(:get, %r{#{API}/servers/43/metrics}).to_return(status: 200, body: { metrics: { time_series: {} } }.to_json)
    assert_nil @client.server_cpu(43, start: 5.minutes.ago, finish: Time.current)
  end

  test "server_type_prices reads gross monthly prices per location" do
    stub_request(:get, "#{API}/server_types?name=cx23").to_return(status: 200, body: {
      server_types: [ { name: "cx23", prices: [ { location: "nbg1", price_monthly: { net: "3.49", gross: "4.1531" } } ] } ]
    }.to_json)
    assert_equal({ "cx23" => { "nbg1" => 4.15 } }, @client.server_type_prices(%w[cx23]))
  end

end
