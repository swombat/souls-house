require "test_helper"
require_relative "../support/github_import_fixtures"

class GithubResidentImportTest < ActiveSupport::TestCase

  include GithubImportFixtures

  test "blocking filenames are bounded relative names and clear on the next report" do
    request = import_request(sync_strategy: "standard")
    paths = [ "memory/weekly journals/été.md", "<script>alert(1)</script>.md", "/private/file",
      "../secret", "a/../b", ".git/config", "C:/secret", "a\\b", "bad\nname", "a" * 501, nil ]
    request.record_sync_health!({ "state" => "blocked", "reason_code" => "dirty_worktree",
      "blocking_paths" => paths, "private_output" => "file contents" })
    assert_equal paths.first(2), request.reload.sync_health_props["blocking_paths"]
    assert_equal true, request.sync_health_props["blocking_paths_truncated"]
    assert_not_includes request.sync_health.to_json, "file contents"

    request.record_sync_health!({ "state" => "blocked", "reason_code" => "dirty_worktree",
      "blocking_paths" => (1..101).map { |i| "memory/#{i}.md" } })
    assert_equal 100, request.sync_health_props["blocking_paths"].size
    assert_equal true, request.sync_health_props["blocking_paths_truncated"]
    request.record_sync_health!({ "state" => "ok", "reason_code" => "synced",
      "blocking_paths" => [ "stale.md" ], "last_success_at" => Time.current.iso8601 })
    assert_not request.reload.sync_health_props.key?("blocking_paths")
    request.record_sync_health!({ "state" => "blocked", "reason_code" => "dirty_worktree" })
    assert_equal [], request.sync_health_props["blocking_paths"]
  end

  test "sync selection and policies are immutable reviewed configuration" do
    request = import_request(sync_strategy: "standard", sync_configuration: {
      "auto_commit_paths" => [ "journals" ], "append_only_paths" => [ "journals" ] })
    assert_not request.update(sync_strategy: "existing")
    request.reload
    assert_not request.update(sync_configuration: { "auto_commit_paths" => [ "private" ] })
    request.reload
    assert request.update(sync_health: { "state" => "unknown" })
  end

  test "sync scopes are literal bounded and policy paths remain within commit scopes" do
    request = import_request
    [ { "auto_commit_paths" => [ "." ] }, { "auto_commit_paths" => [ ".git/config" ] },
      { "auto_commit_paths" => [ "safe" ], "append_only_paths" => [ "other" ] },
      { "auto_commit_paths" => [ "safe/*" ] }, { "unknown" => true } ].each do |config|
      request.reload
      request.assign_attributes(sync_strategy: "standard", sync_configuration: config)
      assert_not request.valid?
    end
  end

  test "safe health projection drops arbitrary strings and surfaces current success age" do
    request = import_request(sync_strategy: "standard")
    request.record_sync_health!({ "state" => "needs_attention", "reason_code" => "merge_conflict",
      "checked_at" => Time.current.iso8601, "last_success_at" => 2.hours.ago.iso8601,
      "rescue_ref" => "rescue/synthetic/20261006T120000000000Z-abcdefabcdef", "rescue_status" => "pushed",
      "private_output" => "secret" })
    props = request.sync_health_props
    assert_equal "needs_attention", props["state"]
    assert_equal "pushed", props["rescue_status"]
    assert_operator props["last_success_age_seconds"], :>=, 7199
    assert_not props.key?("private_output")
    request.record_sync_health!({ "state" => "ok", "reason_code" => "synced", "last_success_at" => 2.hours.ago.iso8601 })
    assert_equal "stale", request.sync_health_props["state"]
    request.record_sync_health!({ "state" => "secret", "reason_code" => "secret", "rescue_ref" => "private" })
    assert_equal "unknown", request.sync_health_props["state"]
    assert_nil request.sync_health_props["rescue_ref"]
    assert_not_includes request.sync_health.to_json, "secret"
  end

  test "current account and connection permissions authorize approval and remain live" do
    assert GithubResidentImport.requestable_by?(accounts(:team_account), users(:user_1))
    assert_not GithubResidentImport.requestable_by?(accounts(:team_account), users(:existing_user))
    request = import_request
    approver = users(:user_1)
    assert_not approver.site_admin
    assert request.approvable_by?(approver)
    assert_not request.approvable_by?(users(:existing_user))
    assert_raises(Account::NotAuthorized) { request.approve!(users(:existing_user), review_revision: request.review_revision) }
    Agents::GithubImportSource.stub(:new, source_stub(request)) do
      assert_enqueued_with(job: GithubResidentImportJob, args: [ request.id ]) do
        request.approve!(approver, review_revision: request.review_revision)
      end
    end
    assert_nil request.approval_error
    assert_equal approver, request.approved_by
    assert_equal request.commit_sha, request.approved_commit_sha
    assert_equal request.credential_fingerprint, request.approved_credential_fingerprint

    request.account.memberships.find_by!(user: approver).update_column(:role, "member")
    assert_match(/Approver no longer has permission/, request.approval_error)
  end

  test "approval expires when the approver loses provisioning permission for the selected connection" do
    connection = import_connection(account: accounts(:team_account))
    request = import_request(connection: connection)
    approver = users(:user_1)
    assert request.approvable_by?(approver)
    Agents::GithubImportSource.stub(:new, source_stub(request)) do
      request.approve!(approver, review_revision: request.review_revision)
    end
    assert_nil request.approval_error

    connection.update!(connected_by_user: users(:existing_user))
    assert request.account.service_credentials_manageable_by?(approver)
    assert_not connection.reload.provisionable_by?(approver)
    assert_match(/Approver no longer has permission/, request.approval_error)
  end

  test "rotation disconnect repository changes and resident configuration changes fail closed" do
    request = import_request
    approve_fixture(request)
    connection = request.service_connection
    connection.update!(credential_fingerprint: "changed")
    assert_match(/credential changed/, request.approval_error)
    connection.update!(credential_fingerprint: request.credential_fingerprint, status: "revoked")
    assert_match(/no longer connected/, request.approval_error)
    connection.update!(status: "connected", credential_metadata: connection.credential_metadata.merge("repository" => "other/repo"))
    assert_match(/repository configuration changed/, request.approval_error)
    connection.update!(credential_metadata: connection.credential_metadata.merge("repository" => request.repository))
    assert_nil request.approval_error

    request.update_column(:approved_commit_sha, "c" * 40)
    assert_match(/Reviewed revision changed/, request.approval_error)
    request.update_column(:approved_commit_sha, request.commit_sha)

    owner, repo = request.repository.split("/")
    agent = request.create_agent!(account: request.account, name: "Configuration gate", runtime: "external",
      home_profile: "portable_v1", portable_home_id: request.portable_home_id,
      github_repo_url: "https://github.com/#{request.repository}", github_repo_owner: owner, github_repo_name: repo,
      container_image: request.approved_image)
    assert_nil request.reload.approval_error
    agent.update_column(:github_repo_url, "https://github.com/other/repo")
    assert_match(/Resident runtime configuration changed/, request.reload.approval_error)
  end

  test "stale review and classic tokens cannot be approved" do
    request = import_request
    Agents::GithubImportSource.stub(:new, source_stub(request)) do
      assert_raises(ArgumentError) { request.approve!(users(:user_1), review_revision: "old") }
      # The classic token gets its own fingerprint on both sides, so only the
      # fine-grained prefix check stands between it and approval.
      fingerprint = Services::GithubTokenAdapter.fingerprint("ghp_synthetic")
      request.service_connection.credential_payload_hash = { "token" => "ghp_synthetic" }
      request.service_connection.credential_fingerprint = fingerprint
      request.service_connection.save!
      request.update_column(:credential_fingerprint, fingerprint)
      assert_raises(ArgumentError) { request.approve!(users(:user_1), review_revision: request.review_revision) }
      assert_nil request.reload.approved_at
    end
  end

  test "reviewed source configuration cannot be mass changed" do
    request = import_request
    assert_not request.update(branch: "other")
    assert_not request.update(commit_sha: "b" * 40)
    assert_not request.update(account: accounts(:team_account))
  end

  test "branch advancement is disclosed separately without changing the pinned seed" do
    request = import_request
    source = source_stub(request)
    source.define_singleton_method(:with_checkout) do |**_, &block|
      block.call("/synthetic", { "identity_id" => request.portable_home_id }, "b" * 40, "main")
    end
    Agents::GithubImportSource.stub(:new, source) { request.approve!(users(:user_1), review_revision: request.review_revision) }
    assert_equal "a" * 40, request.approved_commit_sha
    assert_equal "b" * 40, request.observed_branch_sha_at_approval
    assert_nil request.approval_error
  end

  test "new GitHub imports never inherit service defaults" do
    request = import_request
    request.service_connection.update!(enabled_for_new_agents: true)
    agent = request.create_agent!(account: request.account, name: "No inherited secrets", runtime: "offline",
      home_profile: "portable_v1", portable_home_id: request.portable_home_id)
    assert_empty agent.agent_service_accesses
    another = import_connection(token: "github_pat_other")
    another.update!(enabled_for_new_agents: true)
    another.send(:apply_default_accesses)
    assert_empty agent.reload.agent_service_accesses
  end

  test "credential rotation cannot deliver replaced token through service manifest or reconciliation" do
    request = import_request
    approve_fixture(request)
    owner, repo = request.repository.split("/")
    agent = request.create_agent!(account: request.account, name: "Manifest gate", runtime: "external",
      active: true, home_profile: "portable_v1", portable_home_id: request.portable_home_id,
      github_repo_url: "https://github.com/#{request.repository}", github_repo_owner: owner, github_repo_name: repo,
      container_image: request.approved_image, uuid: SecureRandom.uuid)
    agent.update!(container_name: Agents::Resources.new(agent).container)
    agent.agent_service_accesses.create!(service_connection: request.service_connection)
    assert_equal "github_pat_synthetic", Agents::ServiceManifest.new(agent).to_h.dig("services", 0, "credentials", "token")
    connection = request.service_connection
    connection.credential_payload_hash = { "token" => "github_pat_rotated" }
    connection.update!(credential_fingerprint: "rotated")
    assert_empty Agents::ServiceManifest.new(agent.reload).to_h["services"]
    sandbox = Agents::Sandbox.new(agent)
    sandbox.define_singleton_method(:active_turn?) { false }
    sandbox.define_singleton_method(:container_exists?) { flunk "must not touch Docker before authorization" }
    Agents::Sandbox.stub(:new, sandbox) do
      assert_raises(Agent::RuntimeAvailability::Unavailable) { AccountAgentCredentialsRefreshJob.perform_now(agent.account_id, agent.id) }
    end
  end

  test "account owner refreshes and confirms changed sync policy on the same resident" do
    request = import_request(sync_strategy: "standard", sync_configuration: {
      "auto_commit_paths" => [ "journals" ], "append_only_paths" => [], "allow_destructive_paths" => []
    })
    approve_fixture(request)
    owner, repo = request.repository.split("/")
    agent = request.create_agent!(account: request.account, name: "Policy change", runtime: "external",
      home_profile: "portable_v1", portable_home_id: request.portable_home_id, identity_seeded_at: Time.current,
      github_repo_url: "https://github.com/#{request.repository}", github_repo_owner: owner, github_repo_name: repo,
      container_image: request.approved_image)
    request.update!(status: "ready")
    user = request.requested_by
    assert_not user.site_admin
    policy = { "auto_commit_paths" => [ "journals" ], "append_only_paths" => [ "journals" ],
      "allow_destructive_paths" => [] }
    source = Object.new
    source.define_singleton_method(:with_checkout) do |branch:, **_options, &block|
      block.call("/synthetic", { "identity_id" => request.portable_home_id, "standard_sync" => policy }, "b" * 40, branch)
    end
    connection = request.service_connection
    result = { credential_fingerprint: connection.credential_fingerprint, credential_metadata: connection.credential_metadata }
    definition = connection.definition
    adapter = definition.adapter
    adapter.stub(:connection_attributes, result) do
      definition.stub(:adapter, adapter) do
        connection.stub(:definition, definition) do
          Agents::GithubImportSource.stub(:new, source) { request.refresh_review!(user) }
        end
      end
    end
    assert_equal "pending_review", request.reload.status
    assert request.approval_error
    assert_equal policy, request.sync_configuration
    assert_equal agent.id, request.agent.id
    assert_equal agent.identity_seeded_at, request.agent.identity_seeded_at
    Agents::GithubImportSource.stub(:new, source) do
      assert_enqueued_with(job: GithubResidentImportJob, args: [ request.id ]) do
        request.approve!(user, review_revision: request.review_revision)
      end
    end
    assert_nil request.reload.approval_error
    assert_equal user, request.approved_by
    assert_equal policy, request.sync_configuration
  end

  test "same request refreshes rotated credential review without replacing resident or identity" do
    request = import_request
    approve_fixture(request)
    owner, repo = request.repository.split("/")
    agent = request.create_agent!(account: request.account, name: "Rotation", runtime: "external",
      home_profile: "portable_v1", portable_home_id: request.portable_home_id, identity_seeded_at: Time.current,
      github_repo_url: "https://github.com/#{request.repository}", github_repo_owner: owner, github_repo_name: repo,
      container_image: request.approved_image)
    request.update!(status: "ready")
    connection = request.service_connection
    connection.credential_payload_hash = { "token" => "github_pat_rotated" }
    fingerprint = Services::GithubTokenAdapter.fingerprint("github_pat_rotated")
    connection.update!(credential_fingerprint: fingerprint)
    result = { credential_fingerprint: fingerprint,
      credential_metadata: Services::GithubTokenAdapter.authority_metadata("github_pat_rotated") }
    adapter = connection.definition.adapter
    definition = connection.definition
    adapter.stub(:connection_attributes, result) do
      definition.stub(:adapter, adapter) do
        connection.stub(:definition, definition) do
          Agents::GithubImportSource.stub(:new, source_stub(request)) { request.refresh_review!(request.requested_by) }
        end
      end
    end
    assert_equal "pending_review", request.reload.status
    assert_equal fingerprint, request.credential_fingerprint
    assert_equal agent.id, request.agent.id
    assert_equal agent.identity_seeded_at, request.agent.identity_seeded_at
    assert request.approval_error
    Agents::GithubImportSource.stub(:new, source_stub(request)) do
      request.approve!(users(:user_1), review_revision: request.review_revision)
    end
    assert_nil request.approval_error
    assert_equal fingerprint, request.approved_credential_fingerprint
  end

  test "a home held in this account is refused with a sentence; one held elsewhere is never confirmed" do
    first = import_request
    holder = accounts(:personal_account).agents.new(github_resident_import_id: first.id, name: "Reed",
      model_id: first.model_id, home_profile: "portable_v1", portable_home_id: first.portable_home_id,
      runtime: "offline", active: false, paused: true)
    holder.save!(validate: false)
    assert_nil first.reload.home_holder_error, "the resident this request made does not block its own retries"
    assert_not first.home_held_elsewhere?

    refused = assert_raises(ActiveRecord::RecordInvalid) { import_request(connection: first.service_connection, name: "Again") }
    assert_equal "This home is already linked to Reed. To continue with that resident, open the original import request.",
      refused.record.errors[:portable_home_id].first

    holder.update_columns(deprecated_at: Time.current)
    retired = GithubResidentImport.new(account: first.account, portable_home_id: first.portable_home_id)
    assert_equal "This home is still linked to retired resident Reed. Contact support if you're trying to recover that resident.",
      retired.home_holder_error

    holder.update_columns(account_id: accounts(:team_account).id)
    elsewhere = import_request(connection: first.service_connection, name: "Elsewhere")
    assert elsewhere.persisted?, "the form does not reveal that another account holds the id"
    assert_nil elsewhere.home_holder_error
    assert elsewhere.home_held_elsewhere?
  end


  test "where an import goes changes only through a move" do
    request = import_request
    assert_not request.update(placement: "own_server")
    assert_includes request.errors[:base], "Submit a new request to change reviewed configuration"
  end

  test "a name a resident in this account holds is refused with a sentence, retired or not (#711)" do
    holder = name_holder_agent("Taken")
    connection = import_connection
    refused = assert_raises(ActiveRecord::RecordInvalid) { import_request(connection:, name: "Taken") }
    assert_equal "This account already has a resident called Taken. Choose another name for this import.",
      refused.record.errors[:name].first

    holder.update_columns(deprecated_at: Time.current)
    refused = assert_raises(ActiveRecord::RecordInvalid) { import_request(connection:, name: "Taken") }
    assert_equal "A retired resident in this account is still called Taken. Choose another name for this import.",
      refused.record.errors[:name].first

    holder.update_columns(account_id: accounts(:team_account).id)
    assert import_request(connection:, name: "Taken").persisted?, "a name is only unique within its account"
  end

  test "the resident a request made does not clash with that request's name" do
    request = import_request(name: "Mine")
    name_holder_agent("Mine", github_resident_import_id: request.id)
    assert_nil request.reload.name_holder_error
  end

  test "the worker's status writes are never refused for a name taken later" do
    request = import_request(name: "Later")
    name_holder_agent("Later")
    assert request.update(status: "failed", last_error: "anything"), request.errors.full_messages.to_sentence
  end

  test "approving after the name was taken is refused, leaves the request as it was and queues nothing" do
    request = import_request(name: "Raced")
    name_holder_agent("Raced")
    revision = request.review_revision
    Agents::GithubImportSource.stub(:new, source_stub(request)) do
      assert_no_enqueued_jobs(only: GithubResidentImportJob) do
        refused = assert_raises(GithubResidentImport::NameTaken) { request.approve!(users(:user_1), review_revision: revision) }
        assert_equal "This account already has a resident called Raced. Choose another name for this import.", refused.message
      end
    end
    request.reload
    assert_equal "pending_review", request.status
    assert_nil request.approved_at
    assert_equal revision, request.review_revision
  end

  test "the owner renames a request with no resident, audited, and must approve again" do
    request = import_request(name: "Clash")
    request.update!(status: "failed", last_error: "A sentence")
    old_revision = request.review_revision
    assert_difference -> { AuditLog.where(action: "github_import_renamed").count }, 1 do
      request.rename!("  Fresh  ", by: users(:user_1))
    end
    request.reload
    assert_equal "Fresh", request.name
    assert_equal "pending_review", request.status
    assert_nil request.last_error
    log = AuditLog.where(action: "github_import_renamed").last
    assert_equal({ "from" => "Clash", "to" => "Fresh" }, log.data)
    assert_equal users(:user_1), log.user

    # A review opened before the rename can't approve the renamed request.
    Agents::GithubImportSource.stub(:new, source_stub(request)) do
      assert_raises(ArgumentError) { request.approve!(users(:user_1), review_revision: old_revision) }
    end
    assert_nil request.reload.approved_at
  end

  test "a rename is refused once a resident exists, while approved, to a taken name, or by someone who can't approve" do
    request = import_request(name: "Start")
    assert_raises(Account::NotAuthorized) { request.rename!("Other", by: users(:existing_user)) }

    name_holder_agent("Occupied")
    refused = assert_raises(ActiveRecord::RecordInvalid) { request.rename!("Occupied", by: users(:user_1)) }
    assert_equal "This account already has a resident called Occupied. Choose another name for this import.",
      refused.record.errors[:name].first
    assert_equal "Start", request.reload.name

    approve_fixture(request)
    assert_not request.renamable?
    assert_raises(GithubResidentImport::NameTaken) { request.rename!("Other", by: users(:user_1)) }

    request.update!(status: "failed")
    name_holder_agent("Start", github_resident_import_id: request.id)
    assert_not request.reload.renamable?
    assert_raises(GithubResidentImport::NameTaken) { request.rename!("Other", by: users(:user_1)) }
    assert_equal "Start", request.reload.name
    assert_not AuditLog.where(action: "github_import_renamed").exists?
  end

  test "the name still changes only through a rename" do
    request = import_request
    assert_not request.update(name: "Sideways")
    assert_includes request.errors[:base], "Submit a new request to change reviewed configuration"
  end

  private

  def name_holder_agent(name, account: accounts(:personal_account), **attrs)
    agent = account.agents.new({ name:, model_id: Chat::MODELS.first[:model_id], runtime: "offline",
      active: false, paused: true }.merge(attrs))
    agent.save!(validate: false)
    agent
  end

end
