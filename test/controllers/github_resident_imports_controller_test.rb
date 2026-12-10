require "test_helper"
require_relative "../support/github_import_fixtures"

class GithubResidentImportsControllerTest < ActionDispatch::IntegrationTest

  include GithubImportFixtures

  setup do
    Setting.instance.update!(allow_agents: true)
    @account = accounts(:personal_account)
    login_as(users(:user_1))
  end

  test "an authorized account manager can approve without site-admin status" do
    @account = accounts(:team_account)
    connection = import_connection(account: @account)
    Agents::GithubImportSource.stub(:new, source_stub) do
      assert_difference("GithubResidentImport.count") do
        assert_no_difference("Agent.count") do
          assert_no_enqueued_jobs do
            post account_github_resident_imports_path(@account), params: {
              github_resident_import: { name: "From GitHub", model_id: Chat::MODELS.first[:model_id],
                service_connection_id: connection.public_id, branch: "main", container_image: "evil", home_profile: "mira_v1" }
            }
          end
        end
      end
    end
    request = GithubResidentImport.last
    assert_redirected_to account_github_resident_import_path(@account, request)
    assert_equal "pending_review", request.status

    login_as(users(:existing_user))
    post approve_account_github_resident_import_path(@account, request), params: { confirmed: "true" }
    assert_response :forbidden
    login_as(users(:user_1))
    Agents::GithubImportSource.stub(:new, source_stub(request)) do
      assert_enqueued_with(job: GithubResidentImportJob, args: [ request.id ]) do
        post approve_account_github_resident_import_path(@account, request),
          params: { confirmed: "true", review_revision: request.review_revision }
      end
    end
    assert_equal "approved", request.reload.status
    assert_equal users(:user_1), request.approved_by
    assert_not request.approved_by.site_admin
    assert_nil request.approval_error
  end

  test "show exposes safe authority and account-authorized controls only" do
    request = import_request
    get account_github_resident_import_path(@account, request)
    assert_response :success
    props = inertia_shared_props
    assert_equal "fine_grained", props.dig("github_import", "token_metadata", "token_kind")
    assert_nil props.dig("github_import", "token_metadata", "oauth_scopes")
    assert_equal approve_account_github_resident_import_path(@account, request), props["approve_url"]
    assert_equal refresh_account_github_resident_import_path(@account, request), props["refresh_url"]
    assert_equal true, props["can_approve"]
    assert_equal 12, props.dig("github_import", "credential_fingerprint").length
    assert_not_includes response.body, "github_pat_synthetic"
    assert_not_includes response.body, request.credential_fingerprint
  end

  test "standard selection persists manifest policies rather than user supplied paths" do
    connection = import_connection
    source = source_stub
    source.define_singleton_method(:with_checkout) do |branch:, **_options, &block|
      block.call("/synthetic", { "identity_id" => "synthetic-portable-home", "standard_sync" => {
        "auto_commit_paths" => [ "journals", "identity.md" ],
        "append_only_paths" => [ "journals" ], "allow_destructive_paths" => [] } }, "a" * 40, branch)
    end
    Agents::GithubImportSource.stub(:new, source) do
      post account_github_resident_imports_path(@account), params: {
        github_resident_import: { name: "Standard", model_id: Chat::MODELS.first[:model_id],
          service_connection_id: connection.public_id, branch: "main", sync_strategy: "standard",
          sync_configuration: { auto_commit_paths: [ "." ] } }
      }
    end
    request = GithubResidentImport.last
    assert_equal "standard", request.sync_strategy
    assert_equal [ "journals", "identity.md" ], request.sync_auto_commit_paths
    get account_github_resident_import_path(@account, request)
    props = inertia_shared_props
    assert_equal "standard", props.dig("github_import", "sync_strategy")
    assert_equal [ "journals" ], props.dig("github_import", "sync_append_only_paths")
    assert_equal "unknown", props.dig("github_import", "sync_health", "state")
    assert_equal %w[existing standard], props.fetch("sync_strategies").pluck("value")
    request.record_sync_health!({ "state" => "blocked", "reason_code" => "dirty_worktree",
      "blocking_paths" => [ "memory/weekly-journals/2026-11-02.md" ] })
    get account_github_resident_import_path(@account, request)
    assert_equal [ "memory/weekly-journals/2026-11-02.md" ],
      inertia_shared_props.dig("github_import", "sync_health", "blocking_paths")
    login_as(users(:existing_user))
    get account_github_resident_import_path(@account, request)
    assert_response :not_found
    assert_not_includes response.body, "memory/weekly-journals/2026-11-02.md"
  end

  test "a failed import check tells the person which check failed" do
    connection = import_connection
    source = source_stub
    source.define_singleton_method(:with_checkout) do |**_options|
      raise Agents::GithubImportSource::Error, "Repository must contain a valid portable_v1 home and importable hooks"
    end
    Agents::GithubImportSource.stub(:new, source) do
      post account_github_resident_imports_path(@account), params: {
        github_resident_import: { name: "Janis", model_id: Chat::MODELS.first[:model_id],
          service_connection_id: connection.public_id, branch: "main" }
      }
    end
    assert_redirected_to new_account_github_resident_import_path(@account)
    follow_redirect!
    assert_equal [ "Import request failed: Repository must contain a valid portable_v1 home and importable hooks." ],
      inertia_shared_props.dig("errors", "base")
  end

  test "a request for a home another resident already holds says so" do
    connection = import_connection
    held = import_request(connection: connection)
    agent = @account.agents.new(github_resident_import_id: held.id, name: "Reed", model_id: held.model_id,
      home_profile: "portable_v1", portable_home_id: held.portable_home_id, runtime: "offline", active: false, paused: true)
    agent.save!(validate: false)
    Agents::GithubImportSource.stub(:new, source_stub(held)) do
      assert_no_difference "GithubResidentImport.count" do
        post account_github_resident_imports_path(@account), params: {
          github_resident_import: { name: "Reed again", model_id: Chat::MODELS.first[:model_id],
            service_connection_id: connection.public_id, branch: "main" }
        }
      end
    end
    assert_redirected_to new_account_github_resident_import_path(@account)
    follow_redirect!
    error = inertia_shared_props.dig("errors", "base").first
    assert_equal "Import request failed. This home is already linked to Reed. To continue with that resident, open the original import request.", error
  end

  test "a request under a name a resident in this account has says so (#711)" do
    connection = import_connection
    @account.agents.new(name: "Taken name", model_id: Chat::MODELS.first[:model_id], runtime: "offline",
      active: false, paused: true).save!(validate: false)
    Agents::GithubImportSource.stub(:new, source_stub) do
      assert_no_difference "GithubResidentImport.count" do
        post account_github_resident_imports_path(@account), params: {
          github_resident_import: { name: "Taken name", model_id: Chat::MODELS.first[:model_id],
            service_connection_id: connection.public_id, branch: "main" }
        }
      end
    end
    assert_redirected_to new_account_github_resident_import_path(@account)
    follow_redirect!
    assert_equal [ "Import request failed. This account already has a resident called Taken name. Choose another name for this import." ],
      inertia_shared_props.dig("errors", "base")
  end

  test "approving after the name was taken shows the sentence and queues nothing" do
    request = import_request(name: "Raced")
    @account.agents.new(name: "Raced", model_id: request.model_id, runtime: "offline",
      active: false, paused: true).save!(validate: false)
    Agents::GithubImportSource.stub(:new, source_stub(request)) do
      assert_no_enqueued_jobs(only: GithubResidentImportJob) do
        post approve_account_github_resident_import_path(@account, request),
          params: { confirmed: "true", review_revision: request.review_revision }
      end
    end
    assert_redirected_to account_github_resident_import_path(@account, request)
    assert_equal "Approval failed. This account already has a resident called Raced. Choose another name for this import.",
      flash[:alert]
    assert_equal "pending_review", request.reload.status
  end

  test "the owner renames a request with no resident from its page" do
    request = import_request(name: "Raced")
    get account_github_resident_import_path(@account, request)
    rename = inertia_shared_props.fetch("rename")
    assert_equal rename_account_github_resident_import_path(@account, request), rename.fetch("url")

    @account.agents.new(name: "Also taken", model_id: request.model_id, runtime: "offline",
      active: false, paused: true).save!(validate: false)
    post rename.fetch("url"), params: { name: "Also taken" }
    assert_equal "This account already has a resident called Also taken. Choose another name for this import.", flash[:alert]
    assert_equal "Raced", request.reload.name

    post rename.fetch("url"), params: { name: "Fresh name" }
    assert_redirected_to account_github_resident_import_path(@account, request)
    assert_equal "Fresh name", request.reload.name
    assert_equal "pending_review", request.status

    login_as(users(:existing_user))
    post rename.fetch("url"), params: { name: "Hijack" }
    assert_response :not_found, "someone outside the account can't reach it; a member who can't approve is the model test"
    assert_equal "Fresh name", request.reload.name
  end

  test "no rename control once the import has made its resident" do
    request = import_request
    @account.agents.new(github_resident_import_id: request.id, name: request.name, model_id: request.model_id,
      runtime: "offline", active: false, paused: true).save!(validate: false)
    get account_github_resident_import_path(@account, request)
    assert_nil inertia_shared_props["rename"]
    post rename_account_github_resident_import_path(@account, request), params: { name: "Later" }
    assert_equal GithubResidentImport::RENAME_REFUSED, flash[:alert]
    assert_equal "Imported test resident", request.reload.name
  end

  test "a request for a home held in another account is accepted without saying so" do
    connection = import_connection
    other = accounts(:team_account).agents.new(name: "Elsewhere", model_id: Chat::MODELS.first[:model_id],
      home_profile: "portable_v1", portable_home_id: "synthetic-portable-home", runtime: "offline", active: false, paused: true)
    other.save!(validate: false)
    Agents::GithubImportSource.stub(:new, source_stub) do
      assert_difference "GithubResidentImport.count", 1 do
        post account_github_resident_imports_path(@account), params: {
          github_resident_import: { name: "Same id", model_id: Chat::MODELS.first[:model_id],
            service_connection_id: connection.public_id, branch: "main" }
        }
      end
    end
    created = GithubResidentImport.order(:id).last
    assert_redirected_to account_github_resident_import_path(@account, created)
    follow_redirect!
    assert_not_includes response.body, "linked to"
    assert_not_includes response.body, "Elsewhere"
    assert_not_includes response.body, "another account"
  end

  test "new requests keep existing strategy by default" do
    get new_account_github_resident_import_path(@account)
    assert_equal "existing", inertia_shared_props.fetch("sync_strategies").first.fetch("value")
    assert_equal "existing", import_request.sync_strategy
  end

  test "only a site admin chooses where an import is made, and the choice is recorded" do
    connection = import_connection
    params = ->(placement) {
      { github_resident_import: { name: "Placed", model_id: Chat::MODELS.first[:model_id],
        service_connection_id: connection.public_id, branch: "main", placement: placement } }
    }

    users(:user_1).update_column(:is_site_admin, false)
    assert_not users(:user_1).reload.is_site_admin?, "the fixture user must not be a site admin through an account"
    get new_account_github_resident_import_path(@account)
    assert_nil inertia_shared_props["placement_options"]
    Agents::GithubImportSource.stub(:new, source_stub) do
      post account_github_resident_imports_path(@account), params: params.call("own_server")
    end
    assert_nil GithubResidentImport.last.placement, "a non-admin's request follows the site setting"
    GithubResidentImport.last.destroy!

    users(:user_1).update_column(:is_site_admin, true)
    Setting.instance.update!(new_residents_on_vm: true, vm_resident_limit: 5)
    get new_account_github_resident_import_path(@account)
    options = inertia_shared_props.fetch("placement_options")
    assert_equal "site_setting", options.fetch("default")
    assert_equal %w[site_setting main_server own_server], options.fetch("choices").pluck("value")
    assert_equal "Follow the site setting (now its own server)", options.fetch("choices").first.fetch("label")
    # Left alone, the form pins nothing: the switch decides when it is admitted.
    # (Sent with the switch off: this test house can't order a server.)
    Setting.instance.update!(new_residents_on_vm: false)
    Agents::GithubImportSource.stub(:new, source_stub) do
      post account_github_resident_imports_path(@account), params: params.call("site_setting")
    end
    untouched = GithubResidentImport.last
    assert_nil untouched.placement
    assert_not untouched.own_server?
    Setting.instance.update!(new_residents_on_vm: true)
    assert untouched.own_server?, "an untouched request follows the switch as it is later, not as it was"
    untouched.destroy!
    Agents::GithubImportSource.stub(:new, source_stub) do
      post account_github_resident_imports_path(@account), params: params.call("main_server")
    end
    request = GithubResidentImport.last
    assert_equal "main_server", request.placement,
                 "main server is never refused for the VM switch, which this test house can't satisfy"
    assert_not request.own_server?
    get account_github_resident_import_path(@account, request)
    assert_equal "main_server", inertia_shared_props.dig("github_import", "placement")
  end

  test "only a site admin sees and uses the move control" do
    request = import_request
    users(:user_1).update_column(:is_site_admin, false)
    get account_github_resident_import_path(@account, request)
    assert_nil inertia_shared_props["move"]
    post move_account_github_resident_import_path(@account, request), params: { destination: "own_server" }
    assert_response :forbidden
    assert_nil request.reload.placement

    users(:user_1).update_column(:is_site_admin, true)
    get account_github_resident_import_path(@account, request)
    move = inertia_shared_props.fetch("move")
    assert_equal "own_server", move.fetch("destination"), "the switch is off here, so it would go to the main server"
    post move.fetch("url"), params: { destination: move.fetch("destination") }
    assert_redirected_to account_github_resident_import_path(@account, request)
    assert_equal "own_server", request.reload.placement
  end

  test "a site admin's own-server choice is still checked like a birth when the switch is off" do
    users(:user_1).update_column(:is_site_admin, true)
    Setting.instance.update!(new_residents_on_vm: false)
    connection = import_connection
    get new_account_github_resident_import_path(@account)
    assert_equal "Follow the site setting (now the main server)",
                 inertia_shared_props.dig("placement_options", "choices", 0, "label")
    Agents::GithubImportSource.stub(:new, ->(*) { flunk "a refused request never fetches" }) do
      assert_no_difference("GithubResidentImport.count") do
        post account_github_resident_imports_path(@account), params: {
          github_resident_import: { name: "Own", model_id: Chat::MODELS.first[:model_id],
            service_connection_id: connection.public_id, branch: "main", placement: "own_server" }
        }
      end
    end
    expected = Agents::VmBirthPolicy.current.refusal(kind: :import, own_server: true)
    assert expected, "this test house can't admit a VM, so own server is refused with that reason"
    assert_redirected_to new_account_github_resident_import_path(@account)
  end

  test "members unconfirmed users and cross-account credentials cannot submit" do
    login_as(users(:existing_user))
    get new_account_github_resident_import_path(accounts(:team_account))
    assert_response :forbidden
    login_as(users(:user_1))
    connection = import_connection(account: accounts(:regular_user_account))
    post account_github_resident_imports_path(@account), params: {
      github_resident_import: { name: "Wrong", model_id: Chat::MODELS.first[:model_id],
        service_connection_id: connection.public_id, branch: "main" }
    }
    assert_response :not_found
  end

  test "old fine-grained connection format is classified safely and rotation enables refresh not approval" do
    request = import_request
    request.service_connection.update!(credential_metadata: request.service_connection.credential_metadata.except("token_kind"))
    get new_account_github_resident_import_path(@account)
    assert_equal "fine_grained", inertia_shared_props.dig("connections", 0, "token_metadata", "token_kind")
    assert_nil inertia_shared_props.dig("connections", 0, "token_metadata", "oauth_scopes")
    request.service_connection.credential_payload_hash = { "token" => "github_pat_changed" }
    request.service_connection.save!
    @inertia_props = nil
    get account_github_resident_import_path(@account, request)
    assert inertia_shared_props.dig("github_import", "credential_changed")
    Agents::GithubImportSource.stub(:new, source_stub(request)) do
      assert_no_enqueued_jobs do
        post approve_account_github_resident_import_path(@account, request),
          params: { confirmed: "true", review_revision: request.review_revision }
      end
    end
    assert_equal "pending_review", request.reload.status
    assert_equal "Approval failed. Review the current request and credential.", flash[:alert]
  end

  test "a connection owner in another account cannot view or approve this import" do
    request = import_request
    login_as(users(:user_1))

    get account_github_resident_import_path(accounts(:team_account), request)
    assert_response :not_found

    post approve_account_github_resident_import_path(accounts(:team_account), request),
      params: { confirmed: "true", review_revision: request.review_revision }
    assert_response :not_found
  end

  test "account administrators cannot manage an import using another member's personal connection" do
    connection = import_connection(account: accounts(:team_account))
    request = import_request(connection: connection)
    connection.update!(connected_by_user: users(:existing_user))

    login_as(users(:user_1))
    get account_github_resident_import_path(accounts(:team_account), request)
    assert_response :success
    props = inertia_shared_props
    assert_nil props["approve_url"]
    assert_nil props["refresh_url"]
    assert_nil props["retry_activation_url"]
    assert_equal false, props["can_approve"]

    post approve_account_github_resident_import_path(accounts(:team_account), request),
      params: { confirmed: "true", review_revision: request.review_revision }
    assert_response :forbidden
  end

  private

  def login_as(user)
    delete logout_path
    post login_path, params: { email_address: user.email_address, password: "password123" }
  end

end
