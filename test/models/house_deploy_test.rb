require "test_helper"

class HouseDeployTest < ActiveSupport::TestCase

  setup do
    @calls = []
    @reply = [ 204, {}, nil ]
    calls = @calls
    test = self
    @original_transport = HouseDeploy.transport
    HouseDeploy.transport = ->(method, path, body) { calls << [ method, path, body ]; test.instance_variable_get(:@reply) }
    @original_token_source = HouseDeploy.token_source
    HouseDeploy.token_source = -> { "github_pat_test" }
    @original_deployed = HouseDeploy.deployed_version_source
  end

  teardown do
    HouseDeploy.transport = @original_transport
    HouseDeploy.token_source = @original_token_source
    HouseDeploy.deployed_version_source = @original_deployed
  end

  test "dispatch posts to the workflow pinned to master" do
    config = HouseDeploy.dispatch!("rails")

    assert_equal "Deploy Rails", config[:name]
    assert_equal [ [ :post, "/repos/swombat/souls-house/actions/workflows/deploy-rails.yml/dispatches", { ref: "master" } ] ], @calls
  end

  test "unknown workflow is refused without calling GitHub" do
    assert_raises(HouseDeploy::Error) { HouseDeploy.dispatch!("../ci") }
    assert_empty @calls
  end

  test "no token refuses without calling GitHub" do
    HouseDeploy.token_source = -> { nil }

    error = assert_raises(HouseDeploy::Error) { HouseDeploy.dispatch!("rails") }
    assert_match(/No deploy token/, error.message)
    assert_empty @calls
    assert_equal false, HouseDeploy.status[:configured]
  end

  test "GitHub refusal becomes a readable error" do
    @reply = [ 401, {}, { "message" => "Bad credentials" } ]

    error = assert_raises(HouseDeploy::Error) { HouseDeploy.dispatch!("both") }
    assert_match(/expired or revoked/, error.message)
  end

  test "status keeps only the deploy workflows and reads the token expiry" do
    @reply = [ 200, { "github-authentication-token-expiration" => "2027-10-08 10:00:00 UTC" }, {
      "workflow_runs" => [
        { "id" => 1, "path" => ".github/workflows/ci.yml", "status" => "completed" },
        { "id" => 2, "path" => ".github/workflows/deploy-rails.yml", "status" => "in_progress", "conclusion" => nil,
          "head_sha" => "abcdef1234", "triggering_actor" => { "login" => "swombat" }, "created_at" => "2026-10-08T06:00:00Z",
          "html_url" => "https://github.com/swombat/souls-house/actions/runs/2" }
      ]
    } ]

    status = HouseDeploy.status

    assert status[:configured]
    assert_nil status[:error]
    assert_equal [ 2 ], status[:runs].map { |run| run[:id] }
    run = status[:runs].first
    assert_equal "rails", run[:workflow]
    assert_equal "abcdef1", run[:head_sha]
    assert_equal "swombat", run[:actor]
    assert_equal "2027-10-08T10:00:00Z", status[:token_expires_at]
  end

  test "status reports GitHub failure instead of raising" do
    @reply = [ nil, {}, nil ]

    status = HouseDeploy.status

    assert_equal "GitHub unreachable", status[:error]
    assert_empty status[:runs]
  end

  test "status lists automatic Rails deploys beside manual ones, newest first, without skipped runs" do
    tested = "b" * 40
    manual = { "workflow_runs" => [
      { "id" => 2, "path" => ".github/workflows/deploy-rails.yml", "status" => "completed", "conclusion" => "success",
        "head_sha" => "aaaaaaa111", "created_at" => "2026-10-08T06:00:00Z" }
    ] }
    automatic = { "workflow_runs" => [
      { "id" => 3, "path" => ".github/workflows/deploy-rails-on-green.yml", "status" => "in_progress", "conclusion" => nil,
        "display_title" => "Deploy Rails #{tested}", "head_sha" => "f" * 40,
        "actor" => { "login" => "swombat" }, "created_at" => "2026-10-08T07:00:00Z" },
      { "id" => 4, "path" => ".github/workflows/deploy-rails-on-green.yml", "status" => "completed", "conclusion" => "skipped",
        "head_sha" => "ccccccc333", "created_at" => "2026-10-08T08:00:00Z" }
    ] }
    HouseDeploy.transport = ->(_method, path, _body) {
      path.include?("deploy-rails-on-green.yml/runs") ? [ 200, {}, automatic ] : [ 200, {}, manual ]
    }

    status = HouseDeploy.status
    runs = status[:runs]

    assert_nil status[:partial_error]
    assert_equal [ 3, 2 ], runs.map { |run| run[:id] }
    assert_equal [ "rails_auto", "rails" ], runs.map { |run| run[:workflow] }
    assert_match(/automatic/, runs.first[:name])
    # The commit CI tested, from the run name, not the workflow run's own head_sha.
    assert_equal "bbbbbbb", runs.first[:head_sha]
    assert_nil runs.first[:outcome]
  end

  test "a finished automatic run reports what shipped, not just that it succeeded" do
    run = ->(id) {
      { "id" => id, "path" => ".github/workflows/deploy-rails-on-green.yml", "status" => "completed",
        "conclusion" => "success", "display_title" => "Deploy Rails #{"b" * 40}", "created_at" => "2026-10-08T07:0#{id}:00Z" }
    }
    steps = {
      11 => [ { "name" => "Request deployment and wait for verified outcome", "conclusion" => "success" },
              { "name" => "Deployment verified", "conclusion" => "success" },
              { "name" => "Master moved on, nothing deployed", "conclusion" => "skipped" } ],
      12 => [ { "name" => "Request deployment and wait for verified outcome", "conclusion" => "success" },
              { "name" => "Deployment verified", "conclusion" => "skipped" },
              { "name" => "Master moved on, nothing deployed", "conclusion" => "success" } ],
      13 => [] # the deploy job was skipped (actor gate or off switch)
    }
    HouseDeploy.transport = ->(_method, path, _body) {
      if (id = path[%r{/runs/(\d+)/attempts/1/jobs}, 1])
        [ 200, {}, { "jobs" => [ { "name" => "deploy / deploy", "steps" => steps.fetch(id.to_i) } ] } ]
      elsif path.include?("deploy-rails-on-green.yml/runs")
        [ 200, {}, { "workflow_runs" => [ run.(11), run.(12), run.(13) ] } ]
      else
        [ 200, {}, { "workflow_runs" => [] } ]
      end
    }

    outcomes = HouseDeploy.status[:runs].to_h { |r| [ r[:id], r[:outcome] ] }

    assert_equal({ 11 => "deployed", 12 => "superseded", 13 => "not_deployed" }, outcomes)
  end

  test "a superseded automatic run is red in Actions (#313) and still named superseded" do
    run = ->(id) {
      { "id" => id, "path" => ".github/workflows/deploy-rails-on-green.yml", "status" => "completed",
        "conclusion" => "failure", "display_title" => "Deploy Rails #{"b" * 40}", "created_at" => "2026-10-08T07:0#{id}:00Z" }
    }
    steps = {
      14 => [ { "name" => "Request deployment and wait for verified outcome", "conclusion" => "failure" },
              { "name" => "Deployment verified", "conclusion" => "skipped" },
              { "name" => "Master moved on, nothing deployed", "conclusion" => "success" } ],
      15 => [ { "name" => "Request deployment and wait for verified outcome", "conclusion" => "failure" },
              { "name" => "Deployment verified", "conclusion" => "skipped" },
              { "name" => "Master moved on, nothing deployed", "conclusion" => "skipped" } ],
      16 => [ { "name" => "Request deployment and wait for verified outcome", "conclusion" => "failure" },
              { "name" => "Deployment verified", "conclusion" => "skipped" },
              { "name" => "Master moved on, nothing deployed", "conclusion" => "skipped" },
              { "name" => "A backup held the switch, nothing deployed", "conclusion" => "success" } ]
    }
    HouseDeploy.transport = ->(_method, path, _body) {
      if (id = path[%r{/runs/(\d+)/attempts/1/jobs}, 1])
        [ 200, {}, { "jobs" => [ { "name" => "deploy / deploy", "steps" => steps.fetch(id.to_i) } ] } ]
      elsif path.include?("deploy-rails-on-green.yml/runs")
        [ 200, {}, { "workflow_runs" => [ run.(14), run.(15), run.(16) ] } ]
      else
        [ 200, {}, { "workflow_runs" => [] } ]
      end
    }

    outcomes = HouseDeploy.status[:runs].to_h { |r| [ r[:id], r[:outcome] ] }

    # 15 is a real failure: no outcome, its conclusion speaks. 16 was
    # deferred by a backup holding a resident paused (#1096).
    assert_equal({ 14 => "superseded", 15 => nil, 16 => "deferred" }, outcomes)
  end

  test "a rerun's outcome comes from its own attempt, not the cached first attempt" do
    original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    attempt = 1
    run = { "id" => 21, "path" => ".github/workflows/deploy-rails-on-green.yml", "status" => "completed",
            "conclusion" => "success", "display_title" => "Deploy Rails #{"c" * 40}",
            "created_at" => "2026-10-08T07:00:00Z" }
    steps = {
      1 => [ { "name" => "Deployment verified", "conclusion" => "success" } ],
      2 => [ { "name" => "Deployment verified", "conclusion" => "skipped" },
             { "name" => "Master moved on, nothing deployed", "conclusion" => "success" } ]
    }
    job_paths = []
    HouseDeploy.transport = ->(_method, path, _body) {
      if (n = path[%r{/runs/21/attempts/(\d+)/jobs}, 1])
        job_paths << path
        [ 200, {}, { "jobs" => [ { "steps" => steps.fetch(n.to_i) } ] } ]
      elsif path.include?("deploy-rails-on-green.yml/runs")
        [ 200, {}, { "workflow_runs" => [ run.merge("run_attempt" => attempt) ] } ]
      else
        [ 200, {}, { "workflow_runs" => [] } ]
      end
    }

    first = HouseDeploy.status[:runs].first
    assert_equal [ 1, "deployed" ], [ first[:attempt], first[:outcome] ]

    attempt = 2
    second = HouseDeploy.status[:runs].first
    assert_equal [ 2, "superseded" ], [ second[:attempt], second[:outcome] ]
    assert_equal 2, job_paths.size

    HouseDeploy.status # both attempts now cached
    assert_equal 2, job_paths.size
  ensure
    Rails.cache = original_cache
  end

  test "a failed automatic-run lookup still shows the manual runs and says what is missing" do
    manual = { "workflow_runs" => [
      { "id" => 2, "path" => ".github/workflows/deploy-rails.yml", "status" => "completed", "created_at" => "2026-10-08T06:00:00Z" }
    ] }
    HouseDeploy.transport = ->(_method, path, _body) {
      path.include?("deploy-rails-on-green.yml/runs") ? [ 404, {}, { "message" => "Not Found" } ] : [ 200, {}, manual ]
    }

    status = HouseDeploy.status

    assert_nil status[:error]
    assert_match(/Couldn't list automatic deploys/, status[:partial_error])
    assert_equal [ 2 ], status[:runs].map { |run| run[:id] }
  end

  test "deploying is true while a deploy workflow runs on master" do
    Rails.cache.clear
    @reply = [ 200, {}, { "workflow_runs" => [
      { "path" => ".github/workflows/ci-image.yml", "status" => "in_progress" },
      { "path" => ".github/workflows/deploy-rails-on-green.yml", "status" => "queued" },
      { "path" => ".github/workflows/deploy-rails.yml", "status" => "completed" }
    ] } ]

    assert_equal true, HouseDeploy.deploying?
    assert_includes @calls, [ :get, "/repos/swombat/souls-house/actions/runs?branch=master&status=in_progress&per_page=100", nil ]
  end

  test "deploying asks the three listings at the same time, not one after another" do
    Rails.cache.clear
    arrived = Queue.new
    release = Queue.new
    HouseDeploy.transport = ->(_method, path, _body) {
      arrived << path[/status=(\w+)/, 1]
      release.pop
      [ 200, {}, { "workflow_runs" => [] } ]
    }

    asking = Thread.new { HouseDeploy.deploying? }
    # Each listing holds until released: one after another, only the first
    # would ever arrive.
    statuses = Array.new(3) { Timeout.timeout(5) { arrived.pop } }
    3.times { release << true }

    assert_equal false, asking.value
    assert_equal %w[in_progress queued waiting], statuses.sort
  ensure
    # Let any listing still held go, and wait for it, so a timeout above
    # can't leave a thread calling a transport that teardown has put back.
    release&.close
    asking&.join
  end

  test "deploying stays true when a listing found a run and another raised or couldn't be read" do
    found = [ 200, {}, { "workflow_runs" => [ { "path" => ".github/workflows/ci.yml", "status" => "in_progress" } ] } ]
    empty = [ 200, {}, { "workflow_runs" => [] } ]
    {
      "raised" => -> { raise IOError, "boom" },
      "a row that is not a run" => -> { [ 200, {}, { "workflow_runs" => [ nil ] } ] }
    }.each do |what, broken|
      %w[in_progress queued waiting].permutation(2) do |hit, bad|
        Rails.cache.clear
        HouseDeploy.transport = ->(_method, path, _body) {
          case path[/status=(\w+)/, 1]
          when hit then found
          when bad then broken.call
          else empty
          end
        }

        assert_equal true, HouseDeploy.deploying?, "#{hit} found a run, #{bad} #{what}"
      end
    end
  end

  test "deploying is true when one listing finds a run and another fails" do
    Rails.cache.clear
    HouseDeploy.transport = ->(_method, path, _body) {
      next [ 502, {}, nil ] if path.include?("status=in_progress")

      runs = path.include?("status=queued") ? [ { "path" => ".github/workflows/ci.yml", "status" => "queued" } ] : []
      [ 200, {}, { "workflow_runs" => runs } ]
    }

    assert_equal true, HouseDeploy.deploying?
  end

  test "deploying is unknown, and not an error, when a listing raises" do
    Rails.cache.clear
    HouseDeploy.transport = ->(_method, path, _body) {
      raise IOError, "boom" if path.include?("status=waiting")

      [ 200, {}, { "workflow_runs" => [] } ]
    }

    assert_nil HouseDeploy.deploying?
  end

  test "deploying asks GitHub for active runs only, so a long deploy behind newer finished runs still counts" do
    Rails.cache.clear
    # The unfiltered listing would be 30+ finished runs with this deploy past
    # the end; filtered by status, GitHub returns just the waiting deploy.
    replies = {
      "in_progress" => [ 200, {}, { "workflow_runs" => [] } ],
      "queued" => [ 200, {}, { "workflow_runs" => [] } ],
      "waiting" => [ 200, {}, { "workflow_runs" => [ { "path" => ".github/workflows/deploy-both.yml", "status" => "waiting" } ] } ]
    }
    calls = @calls
    HouseDeploy.transport = ->(method, path, body) { calls << [ method, path, body ]; replies.fetch(path[/status=(\w+)/, 1]) }

    assert_equal true, HouseDeploy.deploying?
    assert_equal %w[in_progress queued waiting], @calls.map { |call| call[1][/status=(\w+)/, 1] }.sort
    assert(@calls.all? { |call| call[1].include?("branch=master") && call[1].include?("per_page=100") })
  end

  test "deploying is unknown when one active listing fails and none found a run" do
    Rails.cache.clear
    calls = @calls
    HouseDeploy.transport = ->(method, path, body) {
      calls << [ method, path, body ]
      path.include?("status=queued") ? [ 502, {}, nil ] : [ 200, {}, { "workflow_runs" => [] } ]
    }

    assert_nil HouseDeploy.deploying?
    assert_equal 3, @calls.size
  end

  test "deploying is true while CI runs on master, before any deploy starts" do
    Rails.cache.clear
    @reply = [ 200, {}, { "workflow_runs" => [ { "path" => ".github/workflows/ci.yml", "status" => "in_progress" } ] } ]

    assert_equal true, HouseDeploy.deploying?
  end

  test "deploying is false when only finished or unrelated runs are listed" do
    Rails.cache.clear
    @reply = [ 200, {}, { "workflow_runs" => [
      { "path" => ".github/workflows/ci-image.yml", "status" => "in_progress" },
      { "path" => ".github/workflows/ci.yml", "status" => "completed" },
      { "path" => ".github/workflows/deploy-both.yml@refs/heads/master", "status" => "completed" }
    ] } ]

    assert_equal false, HouseDeploy.deploying?
  end

  test "deploying is unknown without a token or when GitHub fails" do
    Rails.cache.clear
    @reply = [ nil, {}, nil ]
    assert_nil HouseDeploy.deploying?

    HouseDeploy.token_source = -> { nil }
    @calls.clear
    assert_nil HouseDeploy.deploying?
    assert_empty @calls
  end

  # Master is 7591bb2..., live is 8d7edfc..., CI on master is in the given state.
  def next_deploy_with(ci_runs:, automatic: [], ci_status: 200, master_status: 200, live: "8d7edfc" + "0" * 33, whole: false)
    master = "7591bb2" + "1" * 33
    HouseDeploy.deployed_version_source = -> { live }
    HouseDeploy.transport = ->(_method, path, _body) {
      if path.end_with?("/commits/master")
        next [ master_status, {}, { "message" => "Server Error" } ] unless master_status == 200

        [ 200, {}, { "sha" => master, "html_url" => "https://github.com/c/#{master}",
                     "commit" => { "message" => "Added stripe credentials\n\nmore" } } ]
      elsif path.include?("ci.yml/runs")
        assert_includes path, "head_sha=#{master}"
        [ ci_status, {}, { "workflow_runs" => ci_runs } ]
      elsif path.include?("deploy-rails-on-green.yml/runs")
        [ 200, {}, { "workflow_runs" => automatic } ]
      else
        [ 200, {}, { "workflow_runs" => [] } ]
      end
    }
    whole ? HouseDeploy.status : HouseDeploy.status[:next]
  end

  test "next deploy: master ahead of live and CI still running says it deploys when green" do
    upcoming = next_deploy_with(ci_runs: [ { "status" => "in_progress", "html_url" => "https://ci/1" } ])

    assert_equal "7591bb2", upcoming[:head_sha]
    assert_equal "Added stripe credentials", upcoming[:message]
    assert_equal "waiting_ci", upcoming[:state]
    assert_equal "https://ci/1", upcoming[:url]
  end

  test "next deploy: CI not listed yet is still waiting; green is starting; red and cancelled won't deploy" do
    assert_equal "waiting_ci", next_deploy_with(ci_runs: [])[:state]
    assert_equal "starting", next_deploy_with(ci_runs: [ { "status" => "completed", "conclusion" => "success" } ])[:state]
    assert_equal "ci_failed", next_deploy_with(ci_runs: [ { "status" => "completed", "conclusion" => "failure" } ])[:state]
    assert_equal "ci_cancelled", next_deploy_with(ci_runs: [ { "status" => "completed", "conclusion" => "cancelled" } ])[:state]
    assert_equal "ci_unknown", next_deploy_with(ci_runs: [], ci_status: 500)[:state]
  end

  test "next deploy: nothing when live is master, when its automatic run is listed, or when live is unknown" do
    assert_nil next_deploy_with(ci_runs: [], live: "7591bb2" + "1" * 33)
    assert_nil next_deploy_with(ci_runs: [], live: nil)
    listed = { "id" => 30, "path" => ".github/workflows/deploy-rails-on-green.yml", "status" => "in_progress",
               "display_title" => "Deploy Rails #{"7591bb2" + "1" * 33}", "created_at" => "2026-10-23T19:30:00Z" }
    assert_nil next_deploy_with(ci_runs: [], automatic: [ listed ])
  end

  test "next deploy: a failed master lookup says it is unknown rather than that nothing is coming" do
    status = next_deploy_with(ci_runs: [], master_status: 502, whole: true)
    assert_nil status[:next]
    assert_equal true, status[:next_unknown]

    status = next_deploy_with(ci_runs: [], whole: true)
    assert_equal "waiting_ci", status[:next][:state]
    assert_equal false, status[:next_unknown]

    status = next_deploy_with(ci_runs: [], live: "7591bb2" + "1" * 33, whole: true)
    assert_nil status[:next]
    assert_equal false, status[:next_unknown]
  end

end
