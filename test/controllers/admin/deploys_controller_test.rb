require "test_helper"

class Admin::DeploysControllerTest < ActionDispatch::IntegrationTest

  setup do
    @calls = []
    calls = @calls
    @original_transport = HouseDeploy.transport
    HouseDeploy.transport = lambda do |method, path, body|
      calls << [ method, path, body ]
      method == :post ? [ 204, {}, nil ] : [ 200, {}, { "workflow_runs" => [] } ]
    end
    @original_token_source = HouseDeploy.token_source
    HouseDeploy.token_source = -> { "github_pat_test" }
  end

  teardown do
    HouseDeploy.transport = @original_transport
    HouseDeploy.token_source = @original_token_source
  end

  test "non-admins are sent away and nothing is dispatched" do
    sign_in users(:user_1)

    get admin_deploys_path
    assert_redirected_to root_path

    post admin_deploys_path, params: { workflow: "rails" }
    assert_redirected_to root_path
    assert_empty @calls
  end

  test "unauthenticated users cannot dispatch" do
    post admin_deploys_path, params: { workflow: "rails" }

    assert_redirected_to login_path
    assert_empty @calls
  end

  test "site admin sees the workflows and status" do
    sign_in users(:site_admin_user)

    get admin_deploys_path

    assert_response :success
    assert_equal "admin/deploys", inertia_component
    props = inertia_shared_props
    assert_equal %w[rails runtime chaos both], props["workflows"].map { |w| w["key"] }
    assert props["deploy_status"]["configured"]
  end

  test "site admin dispatch calls GitHub and writes an audit log" do
    sign_in users(:site_admin_user)

    assert_difference -> { AuditLog.where(action: "admin_deploy_dispatched").count }, 1 do
      post admin_deploys_path, params: { workflow: "chaos" }
    end

    assert_redirected_to admin_deploys_path
    assert_equal [ :post, "/repos/swombat/souls-house/actions/workflows/deploy-chaos.yml/dispatches", { ref: "master" } ], @calls.last
    assert_equal "chaos", AuditLog.where(action: "admin_deploy_dispatched").last.data["workflow"]

    follow_redirect!
    assert inertia_shared_props["just_requested"], "the page after a dispatch should know to follow the run"

    get admin_deploys_path
    @inertia_props = nil # the helper memoizes per test
    assert_not inertia_shared_props["just_requested"]
  end

  test "unknown workflow is refused and audited as a failure" do
    sign_in users(:site_admin_user)

    assert_difference -> { AuditLog.where(action: "admin_deploy_failed").count }, 1 do
      post admin_deploys_path, params: { workflow: "ci" }
    end

    assert_redirected_to admin_deploys_path
    assert_empty @calls
    assert_match(/Unknown deploy/, flash[:alert])
  end

  test "status is JSON for site admins" do
    sign_in users(:site_admin_user)
    get status_admin_deploys_path, as: :json
    assert_response :success
    assert_equal true, response.parsed_body["configured"]
    assert_equal [], response.parsed_body["runs"]
  end

  test "status is a bare 404 for non-admins" do
    sign_in users(:user_1)
    get status_admin_deploys_path, as: :json
    assert_response :not_found
  end

  test "site admin pages carry the deploy alarm; other pages and other people don't" do
    DeployAlarmState.create!(state: "stuck", since: 10.minutes.ago, deployed_sha: "f" * 40, master_sha: "e" * 40,
      behind_by: 3, reason: "Last automatic deploy (eeeeeee) failed.", last_checked_at: 1.minute.ago)

    sign_in users(:site_admin_user)
    get admin_deploys_path
    alarm = inertia_shared_props["deploy_alarm"]
    assert_equal "stuck", alarm["state"]
    assert alarm["banner"]
    assert_equal "fffffff", alarm["deployed_short"]

    get root_path
    assert_nil inertia_shared_props_fresh["deploy_alarm"]
  end

  test "site admin deploy page exposes fallback chaos-ref drift when present" do
    drift = {
      pinned_ref: "853a26217f4ccdc0e8ea5768f64f593d330160dd",
      pinned_short: "853a2621",
      recorded_version: "chaos 47.19.3+b172fd58",
      recorded_short: "b172fd58"
    }

    sign_in users(:site_admin_user)
    Backup::LocalAgentRuntimeImage.stub(:fallback_drift, drift) do
      get admin_deploys_path
    end

    assert_response :success
    assert_equal "853a2621", inertia_shared_props.dig("chaos_ref_drift", "pinned_short")
    assert_equal "chaos 47.19.3+b172fd58", inertia_shared_props.dig("chaos_ref_drift", "recorded_version")
  end

  private

  def inertia_shared_props_fresh
    @inertia_props = nil
    inertia_shared_props
  end

end
