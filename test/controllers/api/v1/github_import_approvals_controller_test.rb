require "test_helper"
require_relative "../../../support/github_import_fixtures"

class Api::V1::GithubImportApprovalsControllerTest < ActionDispatch::IntegrationTest

  include GithubImportFixtures

  test "bootstrap honors a current account approver and refuses revoked approval" do
    request = import_request
    approve_fixture(request)
    assert_not request.approved_by.site_admin
    owner, repo = request.repository.split("/")
    agent = request.create_agent!(account: request.account, name: "Bootstrap", runtime: "external",
      home_profile: "portable_v1", portable_home_id: request.portable_home_id,
      github_repo_url: "https://github.com/#{request.repository}", github_repo_owner: owner, github_repo_name: repo,
      container_image: request.approved_image)
    key = ApiKey.generate_for(users(:user_1), name: "synthetic bootstrap", agent: agent)
    headers = { "Authorization" => "Bearer #{key.raw_token}" }
    get api_v1_agent_github_import_approval_path, headers: headers
    assert_response :success
    assert_equal request.approved_credential_fingerprint, response.parsed_body["credential_fingerprint"]
    assert_equal "existing", response.parsed_body["sync_strategy"]
    assert_equal({}, response.parsed_body["sync_configuration"])
    assert_not_includes response.body, "github_pat_synthetic"

    membership = request.account.memberships.find_by!(user: request.approved_by)
    membership.update_column(:role, "member")
    get api_v1_agent_github_import_approval_path, headers: headers
    assert_response :conflict
    assert_equal "github_import_approval_required", response.parsed_body["code"]
    membership.update_column(:role, "owner")
    get api_v1_agent_github_import_approval_path, headers: headers
    assert_response :success

    request.service_connection.update!(credential_fingerprint: "rotated")
    get api_v1_agent_github_import_approval_path, headers: headers
    assert_response :conflict
    assert_equal "github_import_approval_required", response.parsed_body["code"]
    human = ApiKey.generate_for(users(:user_1), name: "synthetic human")
    get api_v1_agent_github_import_approval_path, headers: { "Authorization" => "Bearer #{human.raw_token}" }
    assert_response :forbidden
  end

  # #1279: the resident is inactive and paused while it waits for a site
  # operator to grant runtime trust, and still inactive while it starts after
  # that; github-import-trust-setup and the entrypoint ask for the approval in
  # exactly those states, with its container key.
  test "a waiting import's own key reaches its approval and nothing else" do
    request = import_request
    approve_fixture(request)
    agent, key = waiting_resident(request)
    headers = { "Authorization" => "Bearer #{key.raw_token}" }

    %w[needs_runtime_trust provisioning].each do |status|
      request.update_column(:status, status)
      get api_v1_agent_github_import_approval_path, headers: headers
      assert_response :success, status
      assert_equal request.id.to_s, response.parsed_body["import_id"]
      get api_v1_agent_bookmarks_path, headers: headers
      assert_response :unauthorized, "#{status}: another /api/v1 route"
    end

    %w[approved ready failed pending_review].each do |status|
      request.update_column(:status, status)
      get api_v1_agent_github_import_approval_path, headers: headers
      assert_response :unauthorized, status
    end

    request.update_column(:status, "needs_runtime_trust")
    named = ApiKey.generate_for(users(:user_1), name: "named by the resident", agent: agent)
    get api_v1_agent_github_import_approval_path, headers: { "Authorization" => "Bearer #{named.raw_token}" }
    assert_response :unauthorized, "a key the resident named is not its container key"

    # The control: the same key, active, is let in on the other route too.
    agent.update_columns(active: true)
    get api_v1_agent_bookmarks_path, headers: headers
    assert_response :success
  end

  test "waiting is not approval: an unapproved import's key is let in and refused by the approval check" do
    request = import_request
    request.update_column(:status, "provisioning")
    _agent, key = waiting_resident(request)
    get api_v1_agent_github_import_approval_path, headers: { "Authorization" => "Bearer #{key.raw_token}" }
    assert_response :conflict
    assert_equal "github_import_approval_required", response.parsed_body["code"]
  end

  private

  def waiting_resident(request)
    owner, repo = request.repository.split("/")
    agent = request.create_agent!(account: request.account, name: "Waiting", runtime: "offline",
      home_profile: "portable_v1", portable_home_id: request.portable_home_id,
      github_repo_url: "https://github.com/#{request.repository}", github_repo_owner: owner, github_repo_name: repo,
      container_image: request.approved_image || Agents::Config.default_image)
    agent.update_columns(active: false, paused: true)
    key = ApiKey.generate_for(users(:user_1), name: "container", agent: agent)
    agent.update_columns(outbound_api_key_id: key.id)
    [ agent.reload, key ]
  end

end
