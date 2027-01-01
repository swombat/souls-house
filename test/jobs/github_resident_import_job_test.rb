require "test_helper"
require_relative "../support/github_import_fixtures"

class GithubResidentImportJobTest < ActiveSupport::TestCase

  include GithubImportFixtures

  test "approved import seeds provisions and retries without replacing the home" do
    request = import_request
    approve_fixture(request)
    calls = []
    volume = Object.new
    volume.define_singleton_method(:seed_from_directory!) { |root| calls << [ :seed, root ] }
    sandbox = Object.new
    sandbox.define_singleton_method(:spawn!) { calls << :spawn }
    sandbox.define_singleton_method(:recreate!) { calls << :recreate }
    sandbox.define_singleton_method(:active_turn?) { false }
    sandbox.define_singleton_method(:imported_runtime_trusted?) { true }
    Agents::GithubImportSource.stub(:new, source_stub(request)) do
      Agents::Volume.stub(:new, volume) do
        Agents::Sandbox.stub(:new, sandbox) { GithubResidentImportJob.perform_now(request.id) }
      end
    end
    request.reload
    assert_equal "ready", request.status
    assert_equal [ [ :seed, "/synthetic-home" ], :spawn ], calls
    assert request.agent.identity_seeded_at
    assert_nil request.agent.birth_committed_at
    assert_not request.agent.scheduled_wakes_enabled?
    assert request.agent.trigger_bearer_token.present?, "it was given its own credentials"
    access = request.agent.agent_service_accesses.sole
    assert_equal request.service_connection_id, access.service_connection_id
    assert access.enabled?
    assert_not access.follows_default?
    calls.clear
    request.update!(status: "approved")
    Agents::GithubImportSource.stub(:new, source_stub(request)) do
      Agents::Volume.stub(:new, volume) do
        Agents::Sandbox.stub(:new, sandbox) { GithubResidentImportJob.perform_now(request.id) }
      end
    end
    assert_equal [ :recreate ], calls
  end

  test "changed credential refuses before fetch or Docker" do
    request = import_request
    approve_fixture(request)
    request.service_connection.update!(credential_fingerprint: "changed")
    Agents::GithubImportSource.stub(:new, ->(*) { flunk "must not fetch" }) do
      assert_raises(Agent::RuntimeAvailability::Unavailable) { GithubResidentImportJob.perform_now(request.id) }
    end
    assert_equal "failed", request.reload.status
    assert_nil request.agent
  end

  test "a request that is not approved is left alone" do
    request = import_request
    Agents::GithubImportSource.stub(:new, ->(*) { flunk "must not fetch" }) do
      GithubResidentImportJob.perform_now(request.id)
      holder_named(request.name, request.account)
      GithubResidentImportJob.perform_now(request.id)
    end
    assert_equal "pending_review", request.reload.status
    assert_nil request.last_error
  end

  test "the approved commit is fetched, and any other home, commit or branch makes no resident" do
    request = import_request(sync_strategy: "standard",
      sync_configuration: { "auto_commit_paths" => [ "journals" ], "append_only_paths" => [], "allow_destructive_paths" => [] })
    reviewed = [ { "identity_id" => request.portable_home_id }, request.commit_sha, request.branch ]
    [ [ { "identity_id" => "another-home" }, *reviewed.drop(1) ],
      [ reviewed[0], "b" * 40, reviewed[2] ],
      [ *reviewed.take(2), "another-branch" ] ].each do |manifest, sha, branch|
      approve_fixture(request)
      asked = nil
      source = Object.new
      source.define_singleton_method(:with_checkout) do |**options, &block|
        asked = options
        block.call("/synthetic-home", manifest, sha, branch)
      end
      built = ->(connection, sync_strategy:) {
        assert_equal [ request.service_connection, "standard" ], [ connection, sync_strategy ]
        source
      }
      Agents::GithubImportSource.stub(:new, built) do
        assert_no_difference "Agent.count" do
          assert_raises(Agents::GithubImportSource::Error) { GithubResidentImportJob.perform_now(request.id) }
        end
      end
      assert_equal({ branch: "main", commit_sha: request.approved_commit_sha }, asked)
      assert_equal "failed", request.reload.status
    end
  end

  test "a credential changed during the checkout stops the home being seeded" do
    request = import_request
    approve_fixture(request)
    source = Object.new
    source.define_singleton_method(:with_checkout) do |**, &block|
      request.service_connection.update!(credential_fingerprint: "changed")
      block.call("/synthetic-home", { "identity_id" => request.portable_home_id }, request.commit_sha, request.branch)
    end
    Agents::GithubImportSource.stub(:new, source) do
      Agents::Volume.stub(:new, ->(*) { flunk "must not seed a home" }) do
        assert_raises(Agent::RuntimeAvailability::Unavailable) { GithubResidentImportJob.perform_now(request.id) }
      end
    end
    assert_equal "failed", request.reload.status
    assert_not request.agent.active?
  end

  test "switch turned on during the checkout refuses before a home is made" do
    request = import_request
    approve_fixture(request)
    Setting.instance.update!(new_residents_on_vm: false)
    source = Object.new
    source.define_singleton_method(:with_checkout) do |branch:, commit_sha: nil, &block|
      Setting.instance.update!(new_residents_on_vm: true, vm_resident_limit: 5)
      block.call("/synthetic-home", { "identity_id" => request.portable_home_id }, commit_sha || "a" * 40, branch.presence || "main")
    end
    Agents::GithubImportSource.stub(:new, source) do
      Agents::Volume.stub(:new, ->(*) { flunk "must not seed a home on the house" }) do
        assert_no_difference "Agent.count" do
          GithubResidentImportJob.perform_now(request.id)
        end
      end
    end
    request.reload
    assert_equal "failed", request.status
    expected = Agents::VmBirthPolicy.current.refusal(kind: :import)
    assert expected, "this test house can't admit a VM (no procurement), so the import is refused with that reason"
    assert_equal expected, request.last_error
    assert_nil request.agent
  end

  test "a site admin's main-server choice is made on the house even with the switch on" do
    request = import_request
    request.update_column(:placement, "main_server")
    approve_fixture(request)
    Setting.instance.update!(new_residents_on_vm: true, vm_resident_limit: 5)
    calls = []
    volume = Object.new
    volume.define_singleton_method(:seed_from_directory!) { |root| calls << [ :seed, root ] }
    sandbox = Object.new
    sandbox.define_singleton_method(:spawn!) { calls << :spawn }
    sandbox.define_singleton_method(:active_turn?) { false }
    sandbox.define_singleton_method(:imported_runtime_trusted?) { true }
    Agents::GithubImportStage.stub(:pack, ->(*) { flunk "a main-server import is never staged for a VM" }) do
      Agents::GithubImportSource.stub(:new, source_stub(request)) do
        Agents::Volume.stub(:new, volume) do
          Agents::Sandbox.stub(:new, sandbox) { GithubResidentImportJob.perform_now(request.id) }
        end
      end
    end
    request.reload
    assert_equal "ready", request.status
    assert_equal [ [ :seed, "/synthetic-home" ], :spawn ], calls
    assert_nil request.agent.placement
  end

  test "a request queued before its account started paying makes no unpaid resident" do
    request = import_request
    approve_fixture(request)
    request.account.update!(billing_required: true)
    Agents::GithubImportSource.stub(:new, ->(*) { flunk "must not fetch" }) do
      assert_no_difference "Agent.count" do
        GithubResidentImportJob.perform_now(request.id)
      end
    end
    request.reload
    assert_equal "failed", request.status
    assert_equal Billing::BirthGate::IMPORT_NOT_OPEN, request.last_error
    assert_nil request.agent
  end

  test "an account that starts paying during the checkout makes no unpaid resident" do
    request = import_request
    approve_fixture(request)
    source = Object.new
    source.define_singleton_method(:with_checkout) do |branch:, commit_sha: nil, &block|
      request.account.update!(billing_required: true)
      block.call("/synthetic-home", { "identity_id" => request.portable_home_id }, commit_sha || "a" * 40, branch.presence || "main")
    end
    Agents::GithubImportSource.stub(:new, source) do
      Agents::Volume.stub(:new, ->(*) { flunk "must not seed a home" }) do
        assert_no_difference "Agent.count" do
          GithubResidentImportJob.perform_now(request.id)
        end
      end
    end
    assert_equal "failed", request.reload.status
    assert_nil request.agent
  end

  test "a resident already imported is retried even once its account pays" do
    request = import_request
    approve_fixture(request)
    import_on_house(request)
    assert_equal "ready", request.status
    request.account.update!(billing_required: true)
    request.update!(status: "approved")
    import_on_house(request)
    assert_equal "ready", request.status
  end

  test "approved again, a resident its owner paused stays paused" do
    request = import_request
    approve_fixture(request)
    import_on_house(request)
    assert request.agent.active?
    assert_not request.agent.paused?, "a first start leaves it awake"
    request.agent.update!(paused: true)

    request.update!(status: "approved")
    import_on_house(request)

    assert_equal "ready", request.status
    assert request.agent.active?
    assert request.agent.paused?
  end

  test "a run cut off part-way and delivered again fails, and can be approved and finished" do
    request = import_request
    approve_fixture(request)
    # The worker is killed while the home is being seeded: no rescue runs.
    killed = Object.new
    killed.define_singleton_method(:seed_from_directory!) { |_| throw :killed }
    catch(:killed) do
      Agents::GithubImportSource.stub(:new, source_stub(request)) do
        Agents::Volume.stub(:new, killed) { GithubResidentImportJob.perform_now(request.id) }
      end
    end
    assert_equal "provisioning", request.reload.status

    Agents::GithubImportSource.stub(:new, ->(*) { flunk "must not carry on from an unknown point" }) do
      assert_raises(GithubResidentImportJob::Interrupted) { GithubResidentImportJob.perform_now(request.id) }
    end
    assert_equal "failed", request.reload.status
    assert_equal GithubResidentImportJob::FAILURE_MESSAGE, request.last_error
    assert_not request.agent.active?

    approve_fixture(request)
    import_on_house(request)
    assert_equal "ready", request.status
    assert request.agent.active?
    assert_not request.agent.paused?
  end

  test "approved again mid-turn or without trust, a running resident is not restarted and is stopped" do
    request = import_request
    approve_fixture(request)
    import_on_house(request)

    request.update!(status: "approved")
    assert_raises(Agents::Sandbox::SandboxError) { import_on_house(request, active_turn: true, recreate: -> { flunk "mid-turn" }) }
    assert_equal "failed", request.reload.status
    assert_not request.agent.active?
    assert request.agent.paused?

    approve_fixture(request)
    import_on_house(request)
    assert request.agent.active?

    request.update!(status: "approved")
    import_on_house(request, trusted: false, recreate: -> { flunk "untrusted" })
    assert_equal "needs_runtime_trust", request.status
    assert_not request.agent.active?
    assert request.agent.paused?
  end

  test "seed failures preserve record and never make resident available" do
    request = import_request
    approve_fixture(request)
    volume = Object.new
    volume.define_singleton_method(:seed_from_directory!) { |_| raise Agents::Volume::SeedError, "private token secret" }
    Agents::GithubImportSource.stub(:new, source_stub(request)) do
      Agents::Volume.stub(:new, volume) do
        assert_raises(Agents::Volume::SeedError) { GithubResidentImportJob.perform_now(request.id) }
      end
    end
    assert_equal "failed", request.reload.status
    assert request.agent
    assert_not request.agent.active?
    assert_nil request.agent.identity_seeded_at
    assert_not_includes request.last_error, "private token"
  end

  test "untrusted runtime stays seeded inactive and permits explicit operator activation retry" do
    request = import_request
    approve_fixture(request)
    calls = []
    volume = Object.new
    volume.define_singleton_method(:seed_from_directory!) { |_| calls << :seed }
    sandbox = Object.new
    sandbox.define_singleton_method(:imported_runtime_trusted?) { false }
    sandbox.define_singleton_method(:spawn!) { flunk "must not start code before operator trust" }
    Agents::GithubImportSource.stub(:new, source_stub(request)) do
      Agents::Volume.stub(:new, volume) do
        Agents::Sandbox.stub(:new, sandbox) { GithubResidentImportJob.perform_now(request.id) }
      end
    end
    assert_equal [ :seed ], calls
    assert_equal "needs_runtime_trust", request.reload.status
    assert request.agent.identity_seeded_at
    assert_not request.agent.active?
    assert request.agent.paused?
    assert_enqueued_with(job: GithubResidentImportJob, args: [ request.id ]) { request.retry_activation!(users(:user_1)) }
    assert_equal "approved", request.status
    sandbox.define_singleton_method(:imported_runtime_trusted?) { true }
    sandbox.define_singleton_method(:spawn!) { calls << :spawn }
    Agents::GithubImportSource.stub(:new, source_stub(request)) do
      Agents::Volume.stub(:new, volume) do
        Agents::Config.stub(:default_image, "helixkit-agent-runtime:new-deployment") do
          Agents::Sandbox.stub(:new, ->(agent) {
            assert_equal "helixkit-agent-runtime:new-deployment", agent.container_image
            sandbox
          }) { GithubResidentImportJob.perform_now(request.id) }
        end
      end
    end
    assert_equal [ :seed, :spawn ], calls
    assert_equal "ready", request.reload.status
    assert_not_equal request.approved_image, request.agent.container_image
    assert_nil request.approval_error
  end

  # A first import of the home, left waiting for runtime trust, as Reed's was
  # (JroAMY, 23 Nov).
  def import_until_trust(request)
    import_on_house(request, trusted: false)
    assert_equal "needs_runtime_trust", request.status
    request.agent
  end

  test "a second import of a home another resident holds fails with a sentence and is never left provisioning" do
    first = import_request
    second = import_request(connection: first.service_connection, name: "Second try")
    approve_fixture(first)
    holder = import_until_trust(first)
    approve_fixture(second)
    Agents::GithubImportSource.stub(:new, ->(*) { flunk "refused before the repository is fetched" }) do
      assert_no_difference "Agent.count" do
        GithubResidentImportJob.perform_now(second.id)
      end
    end
    second.reload
    assert_equal "failed", second.status
    assert_equal second.home_holder_error, second.last_error
    assert_equal "This home is already linked to #{holder.name}. To continue with that resident, open the original import request.", second.last_error
    assert_nil second.agent
    assert_equal "needs_runtime_trust", first.reload.status, "the resident that holds the home is untouched"
  end

  test "a home taken while the repository is fetched is refused before a home is made" do
    first = import_request
    second = import_request(connection: first.service_connection, name: "Second try")
    approve_fixture(first)
    approve_fixture(second)
    source = Object.new
    source.define_singleton_method(:with_checkout) do |branch:, commit_sha: nil, &block|
      # The first import makes its resident while this one is fetching.
      first.account.agents.new(github_resident_import_id: first.id, name: first.name, model_id: first.model_id,
        home_profile: "portable_v1", portable_home_id: first.portable_home_id,
        runtime: "offline", active: false, paused: true).save!(validate: false)
      block.call("/synthetic-home", { "identity_id" => second.portable_home_id }, commit_sha || "a" * 40, branch.presence || "main")
    end
    Agents::GithubImportSource.stub(:new, source) do
      GithubResidentImportJob.perform_now(second.id)
    end
    second.reload
    assert_equal "failed", second.status
    assert_includes second.last_error, "already linked to"
    assert_nil second.agent
  end

  test "the failure rescue marks the request failed even when the resident it built can't be saved" do
    first = import_request
    second = import_request(connection: first.service_connection, name: "Second try")
    approve_fixture(first)
    import_until_trust(first)
    approve_fixture(second)
    # The holder appears between the check and the save (a race the check
    # can't close): the unique home makes saving the new resident fail.
    second = GithubResidentImport.find(second.id)
    second.define_singleton_method(:home_holder_error) { nil }
    GithubResidentImport.stub(:find, second) do
      Agents::GithubImportSource.stub(:new, source_stub(second)) do
        Agents::Volume.stub(:new, ->(*) { flunk "no home is seeded" }) do
          assert_raises(ActiveRecord::RecordInvalid) { GithubResidentImportJob.perform_now(second.id) }
        end
      end
    end
    fresh = GithubResidentImport.find_by(id: second.id)
    assert_equal "failed", fresh.status, "never left provisioning with no message"
    assert_match(/Import or runtime setup failed/, fresh.last_error)
    assert_nil fresh.agent
  end

  test "a home held in another account fails like any setup failure and confirms nothing" do
    first = import_request
    second = import_request(connection: first.service_connection, name: "Second try")
    approve_fixture(second)
    accounts(:team_account).agents.new(name: "Elsewhere", model_id: first.model_id, home_profile: "portable_v1",
      portable_home_id: first.portable_home_id, runtime: "offline", active: false, paused: true).save!(validate: false)
    Agents::GithubImportSource.stub(:new, ->(*) { flunk "refused before the repository is fetched" }) do
      assert_no_difference "Agent.count" do
        GithubResidentImportJob.perform_now(second.id)
      end
    end
    second.reload
    assert_equal "failed", second.status
    assert_equal GithubResidentImportJob::FAILURE_MESSAGE, second.last_error
    assert_nil second.agent
  end

  test "a name taken before the job runs fails with the sentence, before the repository is fetched (#711)" do
    request = import_request(name: "Already here")
    approve_fixture(request)
    holder_named("Already here", request.account)
    Agents::GithubImportSource.stub(:new, ->(*) { flunk "refused before the repository is fetched" }) do
      assert_no_difference "Agent.count" do
        GithubResidentImportJob.perform_now(request.id)
      end
    end
    request.reload
    assert_equal "failed", request.status
    assert_equal "This account already has a resident called Already here. Choose another name for this import.", request.last_error
    assert_nil request.agent
  end

  test "a name taken between the check and the save still leaves the plain reason" do
    request = import_request(name: "Raced name")
    approve_fixture(request)
    holder_named("Raced name", request.account)
    request = racing_name_check(request)
    GithubResidentImport.stub(:find, request) do
      Agents::GithubImportSource.stub(:new, source_stub(request)) do
        Agents::Volume.stub(:new, ->(*) { flunk "no home is seeded" }) do
          refused = assert_raises(ActiveRecord::RecordInvalid) { GithubResidentImportJob.perform_now(request.id) }
          assert_equal [ :name ], refused.record.errors.details.keys
        end
      end
    end
    fresh = GithubResidentImport.find_by(id: request.id)
    assert_equal "failed", fresh.status
    assert_equal "This account already has a resident called Raced name. Choose another name for this import.", fresh.last_error
    assert_nil fresh.agent
  end

  test "a resident refused for its name and something else keeps the general message" do
    request = import_request(name: "Two problems")
    approve_fixture(request)
    # Holds both the name and the home: the save fails on two fields.
    holder_named("Two problems", request.account, portable_home_id: request.portable_home_id)
    request = racing_name_check(request)
    request.define_singleton_method(:home_holder_error) { nil }
    GithubResidentImport.stub(:find, request) do
      Agents::GithubImportSource.stub(:new, source_stub(request)) do
        Agents::Volume.stub(:new, ->(*) { flunk "no home is seeded" }) do
          refused = assert_raises(ActiveRecord::RecordInvalid) { GithubResidentImportJob.perform_now(request.id) }
          assert_equal %i[name portable_home_id], refused.record.errors.details.keys.sort
        end
      end
    end
    assert_equal GithubResidentImportJob::FAILURE_MESSAGE, GithubResidentImport.find(request.id).last_error
  end

  test "an unrelated invalid record keeps the general message" do
    request = import_request(name: "Unrelated")
    approve_fixture(request)
    invalid = GithubResidentImport.new
    invalid.errors.add(:name, :taken)
    Agents::GithubImportSource.stub(:new, ->(*) { raise ActiveRecord::RecordInvalid, invalid }) do
      assert_raises(ActiveRecord::RecordInvalid) { GithubResidentImportJob.perform_now(request.id) }
    end
    assert_equal GithubResidentImportJob::FAILURE_MESSAGE, request.reload.last_error
  end

  test "a name taken after the validation passed, caught by the name index, still leaves the plain reason" do
    request = import_request(name: "Index raced")
    approve_fixture(request)
    holder_named("Index raced", request.account)
    # A real violation of the name index, as the job's insert would raise it.
    violation = unique_violation(name: "Index raced", account: request.account)
    assert_equal "index_agents_on_account_id_and_name",
      violation.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
    # The insert is simulated at the checkout, so only the first check runs.
    request = racing_name_check(request, misses: 1)
    GithubResidentImport.stub(:find, request) do
      Agents::GithubImportSource.stub(:new, ->(*) { raise violation }) do
        assert_raises(ActiveRecord::RecordNotUnique) { GithubResidentImportJob.perform_now(request.id) }
      end
    end
    request = GithubResidentImport.find_by(id: request.id)
    assert_equal "failed", request.status
    assert_equal "This account already has a resident called Index raced. Choose another name for this import.", request.last_error
  end

  test "another unique index keeps the general message even when the name is also taken" do
    request = import_request(name: "Home raced")
    approve_fixture(request)
    holder_named("Home raced", request.account, portable_home_id: "held-home")
    violation = unique_violation(name: "Different name", account: request.account, portable_home_id: "held-home")
    assert_equal "index_agents_on_portable_home_id",
      violation.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
    # The insert is simulated at the checkout, so only the first check runs.
    request = racing_name_check(request, misses: 1)
    GithubResidentImport.stub(:find, request) do
      Agents::GithubImportSource.stub(:new, ->(*) { raise violation }) do
        assert_raises(ActiveRecord::RecordNotUnique) { GithubResidentImportJob.perform_now(request.id) }
      end
    end
    assert_equal GithubResidentImportJob::FAILURE_MESSAGE, GithubResidentImport.find_by(id: request.id).last_error
  end

  private

  # One whole run on the house: a trusted runtime that seeds and starts.
  def import_on_house(request, trusted: true, active_turn: false, recreate: -> { })
    volume = Object.new
    volume.define_singleton_method(:seed_from_directory!) { |_| }
    sandbox = Object.new
    sandbox.define_singleton_method(:spawn!) { }
    sandbox.define_singleton_method(:recreate!) { recreate.call }
    sandbox.define_singleton_method(:active_turn?) { active_turn }
    sandbox.define_singleton_method(:imported_runtime_trusted?) { trusted }
    Agents::GithubImportSource.stub(:new, source_stub(request)) do
      Agents::Volume.stub(:new, volume) do
        Agents::Sandbox.stub(:new, sandbox) { GithubResidentImportJob.perform_now(request.id) }
      end
    end
    request.reload
  end

  # A real unique violation from PostgreSQL, raised inside a savepoint so the
  # test's transaction survives it.
  def unique_violation(name:, account:, **attrs)
    Agent.transaction(requires_new: true) { holder_named(name, account, **attrs) }
    flunk "expected a unique violation"
  rescue ActiveRecord::RecordNotUnique => violation
    violation
  end

  def holder_named(name, account, **attrs)
    account.agents.new({ name:, model_id: Chat::MODELS.first[:model_id], runtime: "offline",
      active: false, paused: true }.merge(attrs)).tap { |agent| agent.save!(validate: false) }
  end

  # The race the checks can't close: the refusal checks (at the start and,
  # when the checkout is reached, after it) miss the holder, as if it appeared just after them;
  # the failure rescue then reads the name as it really is.
  def racing_name_check(request, misses: 2)
    request = GithubResidentImport.find(request.id)
    checks = 0
    real = GithubResidentImport.instance_method(:name_holder_error)
    request.define_singleton_method(:name_holder_error) do
      checks += 1
      checks <= misses ? nil : real.bind_call(self)
    end
    request
  end

end
