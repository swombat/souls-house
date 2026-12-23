require "test_helper"
require "webmock/minitest"

class Agents::RuntimeChecksControllerTest < ActionDispatch::IntegrationTest

  setup do
    @user = users(:user_1)
    @account = accounts(:personal_account)
    @agent = agents(:research_assistant)
    @agent.update!(
      runtime: "external", uuid: SecureRandom.uuid_v7, endpoint_url: "https://agent.example.com",
      trigger_bearer_token: "tr_valid", health_state: "healthy", consecutive_health_failures: 0
    )
    sign_in @user
  end

  test "legacy identity export audits the owner and resident without private contents" do
    assert_predicate @agent.system_prompt, :present?
    @agent.memories.create!(content: "Private legacy memory", memory_type: :core)

    assert_difference "AuditLog.count", 1 do
      get identity_export_account_agent_path(@account, @agent)
      assert_response :success
      assert_equal "application/gzip", response.media_type
    end

    audit = AuditLog.last
    assert_equal "export_resident_identity", audit.action
    assert_equal @user, audit.user
    assert_equal @account, audit.account
    assert_equal @agent, audit.auditable
    assert_empty audit.data
  end

  test "legacy identity export does not audit a failed archive build" do
    exporter = Object.new
    def exporter.build = raise("synthetic archive build failure")

    AgentIdentityExporter.stub(:new, exporter) do
      assert_no_difference "AuditLog.count" do
        error = assert_raises(RuntimeError) { get identity_export_account_agent_path(@account, @agent) }
        assert_equal "synthetic archive build failure", error.message
      end
    end
  end

  test "legacy identity export does not audit a refused account member" do
    member = users(:existing_user)
    account = accounts(:team_account)
    agent = agents(:other_account_agent)
    assert_equal "member", member.memberships.find_by!(account: account).role
    sign_in member

    assert_no_difference "AuditLog.count" do
      get identity_export_account_agent_path(account, agent), as: :json
      assert_response :forbidden
    end
  end

  test "test request probes the existing external runtime" do
    trigger = stub_request(:post, "https://agent.example.com/trigger")
      .with(headers: { "Authorization" => "Bearer tr_valid" })
      .to_return(status: 200, body: { status: "accepted" }.to_json)

    post send_test_request_account_agent_path(@account, @agent)
    assert_response :success
    assert_equal "runtime_reachable", response.parsed_body["status"]
    assert response.parsed_body["conversation_id"].present?
    assert_requested trigger
    assert_equal [ "human" ], @agent.agent_runtime_interactions.order(:id).last.wake_source_kinds
  end

  test "orientation retains journal verification for an existing promoted resident" do
    journal = Object.new
    def journal.snapshot = {}
    def journal.grown_since?(_before) = true
    trigger = stub_request(:post, "https://agent.example.com/trigger")
      .with(headers: { "Authorization" => "Bearer tr_valid" })
      .to_return(status: 200, body: { status: "ok", stdout: "oriented" }.to_json)

    Agents::DailyJournalStatus.stub(:new, journal) do
      post send_orientation_account_agent_path(@account, @agent)
    end
    assert_response :success
    assert_equal "orientation_sent", response.parsed_body["status"]
    assert response.parsed_body["oriented"]
    assert @agent.reload.oriented_at
    assert_nil @agent.birth_committed_at
    assert_requested trigger
  end

  test "deprecated residents cannot be probed or oriented" do
    @agent.update_columns(runtime: "deprecated")
    assert_no_difference [ "Chat.count", "Message.count", "ApiKey.count" ] do
      post send_test_request_account_agent_path(@account, @agent)
      assert_response :conflict
      post send_orientation_account_agent_path(@account, @agent)
      assert_response :unprocessable_entity
    end
    assert_not_requested :post, "https://agent.example.com/trigger"
  end

  test "promotion and tool execution routes are retired" do
    helpers = Rails.application.routes.url_helpers
    %i[begin_promote_account_agent_path cancel_promote_account_agent_path promote_account_agent_path
       account_agent_refinement_path account_agent_initiation_path message_hallucination_fix_path].each do |helper|
      assert_not helpers.respond_to?(helper), helper
    end
  end

end
