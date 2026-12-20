require "test_helper"
require "open3"

class HostDeployRestartTest < ActiveSupport::TestCase

  setup do
    @agent = agents(:research_assistant)
    @agent.update!(container_name: "fixture", container_image: "fixture:old")
    @previous_env = ENV.to_h.slice("DEPLOY_RESIDENT_ID", "DEPLOY_RESIDENT_IMAGE", "DEPLOY_CHAOS_VERSION")
    ENV["DEPLOY_RESIDENT_ID"] = @agent.id.to_s
    ENV["DEPLOY_RESIDENT_IMAGE"] = "fixture:new"
    ENV["DEPLOY_CHAOS_VERSION"] = "chaos 47.10.0"
    @success = Struct.new(:success?, :exitstatus).new(true, 0)
    @idle = Struct.new(:success?, :exitstatus).new(false, 11)
    @docker_failed = Struct.new(:success?, :exitstatus).new(false, 1)
    @mounts = [{ "Type" => "volume", "Name" => "fixture", "Source" => "/fixture", "Destination" => "/home/agent" }].to_json
  end

  teardown do
    %w[DEPLOY_RESIDENT_ID DEPLOY_RESIDENT_IMAGE DEPLOY_CHAOS_VERSION].each do |key|
      @previous_env.key?(key) ? ENV[key] = @previous_env[key] : ENV.delete(key)
    end
  end

  IDLE_CHECK = ["docker", "exec", "fixture", "sh", "-c", 'pgrep -x chaos >/dev/null; exit $(($? + 10))'].freeze

  def run_script
    output, = capture_io { load Rails.root.join("ops/deploy/roll-resident.rb") }
    JSON.parse(output.lines.last)
  end

  def docker_idle_and_mounts(&block)
    capture = ->(*args) {
      case args
      when IDLE_CHECK then ["", "", @idle]
      when ["docker", "inspect", "--format", "{{json .Mounts}}", "fixture"] then [@mounts, "", @success]
      when ["docker", "inspect", "--format", "{{.Config.Image}}", "fixture"] then ["fixture:new\n", "", @success]
      when ["docker", "exec", "fixture", "chaos", "--version"] then ["chaos 47.10.0\n", "", @success]
      else raise "Unexpected Docker call"
      end
    }
    Open3.stub(:capture3, capture, &block)
  end

  test "pending turns leave resident and queue unchanged" do
    interaction = AgentRuntimeInteraction.create!(agent: @agent, trigger_kind: "wake",
      session_id: "fixture-session", started_at: Time.current, endpoint_url: "https://runtime.example.test")
    turn = ResidentTurn.enqueue!(interaction, {session_id: "fixture-session"})
    Agents::Sandbox.stub(:new, ->(*) { flunk "Busy resident must not restart" }) do
      assert_equal "busy", run_script.fetch("result")
    end
    assert_equal "queued", turn.reload.state
    assert_equal "fixture:old", @agent.reload.container_image
    assert @agent.active?
  end

  # #765: Docker's own failure (a paused container exits 1) is not pgrep
  # saying "no chaos", so it never licenses a recreate, even with the
  # backup's lock free (a backup that ended between the two steps, or an
  # old backup worker that doesn't take the lock).
  test "a failed docker exec is busy, not idle, even when no backup holds the lock" do
    @idle = @docker_failed
    docker_idle_and_mounts do
      Agents::Sandbox.stub(:new, ->(*) { flunk "a Docker failure must not license a recreate" }) do
        assert_equal "busy", run_script.fetch("result")
      end
    end
    assert_nil @agent.reload.runtime_roll_started_at
    assert_equal "fixture:old", @agent.container_image
  end

  # #765: a resident its backup holds is not recreated, even if step 1 read
  # it as idle; step 2 takes the backup's lock and answers busy.
  test "a resident its backup holds is not recreated: busy, and the hold is cleared" do
    observer = PG.connect(dbname: ActiveRecord::Base.connection_db_config.database)
    observer.exec(Backup::AgentRestic.quiesce_lock_sql("pg_advisory_lock", @agent))
    docker_idle_and_mounts do
      Agents::Sandbox.stub(:new, ->(*) { flunk "a resident paused for backup must not be recreated" }) do
        assert_equal "busy", run_script.fetch("result")
      end
    end
    assert_nil @agent.reload.runtime_roll_started_at
    assert_equal "fixture:old", @agent.container_image
    assert @agent.active?
  ensure
    observer&.exec("SELECT pg_advisory_unlock_all()")
    observer&.close
  end

  test "healthy recreation preserves originally inactive availability" do
    @agent.update!(active: false, paused: true)
    sandbox = Minitest::Mock.new
    sandbox.expect(:recreate!, true)
    client = Minitest::Mock.new
    client.expect(:turn_status, {status: 404, body: {"ledger_id" => "fixture"}}, [String])
    docker_idle_and_mounts do
      Agents::Sandbox.stub(:new, sandbox) do
        Agents::Endpoint.stub(:url_for, "https://runtime.example.test") do
          ChaosTriggerClient.stub(:new, client) do
            assert_equal "healthy", run_script.fetch("result")
          end
        end
      end
    end
    sandbox.verify
    client.verify
    assert_equal "fixture:new", @agent.reload.container_image
    assert_not @agent.active?
    assert @agent.paused?
  end

  test "the roll hold is set while the container restarts and cleared after" do
    seen = nil
    sandbox = Object.new
    sandbox.define_singleton_method(:recreate!) { seen = Agent.find(ENV["DEPLOY_RESIDENT_ID"]).runtime_roll_started_at }
    client = Minitest::Mock.new
    client.expect(:turn_status, {status: 404, body: {"ledger_id" => "fixture"}}, [String])
    docker_idle_and_mounts do
      Agents::Sandbox.stub(:new, sandbox) do
        Agents::Endpoint.stub(:url_for, "https://runtime.example.test") do
          ChaosTriggerClient.stub(:new, client) do
            assert_equal "healthy", run_script.fetch("result")
          end
        end
      end
    end
    assert seen, "turn admission must see the hold during the restart"
    assert_nil @agent.reload.runtime_roll_started_at
    assert @agent.active?
  end

  test "a turn queued during the roll waits and is admitted after it" do
    interaction = AgentRuntimeInteraction.create!(agent: @agent, trigger_kind: "wake",
      session_id: "fixture-session", started_at: Time.current, endpoint_url: "https://runtime.example.test")
    turn = nil
    sandbox = Object.new
    sandbox.define_singleton_method(:recreate!) do
      turn = ResidentTurn.enqueue!(interaction, {session_id: "fixture-session"})
      raise "admitted mid-roll" if ResidentTurn.admit!.include?(turn.id)
    end
    client = Minitest::Mock.new
    client.expect(:turn_status, {status: 404, body: {"ledger_id" => "fixture"}}, [String])
    docker_idle_and_mounts do
      Agents::Sandbox.stub(:new, sandbox) do
        Agents::Endpoint.stub(:url_for, "https://runtime.example.test") do
          ChaosTriggerClient.stub(:new, client) do
            assert_equal "healthy", run_script.fetch("result")
          end
        end
      end
    end
    assert_equal "queued", turn.reload.state
  end

  test "a hold already set is never taken over" do
    @agent.update!(runtime_roll_started_at: 1.hour.ago)
    docker_idle_and_mounts do
      Agents::Sandbox.stub(:new, ->(*) { flunk "Held resident must not restart" }) do
        assert_equal "held", run_script.fetch("result")
      end
    end
    assert @agent.reload.runtime_roll_started_at
  end

  test "failed recreation clears the hold along with switching the resident off" do
    sandbox = Object.new
    def sandbox.recreate! = raise("fixture failure")
    docker_idle_and_mounts do
      Agents::Sandbox.stub(:new, sandbox) do
        assert_raises(RuntimeError) { run_script }
      end
    end
    assert_nil @agent.reload.runtime_roll_started_at
  end

  test "failed recreation leaves a visible hold not a silent rollback" do
    sandbox = Object.new
    def sandbox.recreate! = raise("fixture failure")
    docker_idle_and_mounts do
      Agents::Sandbox.stub(:new, sandbox) do
        assert_raises(RuntimeError) { run_script }
      end
    end
    assert_not @agent.reload.active?
    assert @agent.paused?
    assert_equal "fixture:new", @agent.container_image
    hold = AuditLog.find_by!(action: "resident_switched_off_by_roll", auditable: @agent)
    assert_nil hold.user
    notice = Chat.find(hold.data.fetch("chat_id")).messages.sole
    assert_equal "system", notice.role
    assert_includes notice.content, "#{@agent.name} was switched off by a failed house update"
  end

  test "a failing notice never hides the roll's own failure" do
    sandbox = Object.new
    def sandbox.recreate! = raise("fixture failure")
    docker_idle_and_mounts do
      Agents::Sandbox.stub(:new, sandbox) do
        ResidentSwitchedOffNotice.stub(:switched_off!, ->(*) { raise "notice failure" }) do
          error = assert_raises(RuntimeError) { run_script }
          assert_equal "fixture failure", error.message
        end
      end
    end
    assert_not @agent.reload.active?
  end

  # Everything a roll needs to pass every check; the block runs inside.
  def verified_roll(&block)
    sandbox = Minitest::Mock.new
    sandbox.expect(:recreate!, true)
    client = Minitest::Mock.new
    client.expect(:turn_status, {status: 404, body: {"ledger_id" => "fixture"}}, [String])
    docker_idle_and_mounts do
      Agents::Sandbox.stub(:new, sandbox) do
        Agents::Endpoint.stub(:url_for, "https://runtime.example.test") do
          ChaosTriggerClient.stub(:new, client, &block)
        end
      end
    end
  end

  # The roll's own resident, whose restore write (the one that puts the
  # availability back after a verified roll) fails `times` times with `error`.
  def resident_whose_restore_fails(error, times:)
    failures = 0
    @agent.define_singleton_method(:update!) do |attributes = {}, **keywords|
      attributes = attributes.merge(keywords)
      restoring = attributes.key?(:runtime_roll_started_at) &&
        attributes[:runtime_roll_started_at].nil? && attributes[:active] == true
      if restoring && failures < times
        failures += 1
        raise error, "fixture #{error.name}"
      end
      super(attributes)
    end
    @agent
  end

  def switched_off_notices
    AuditLog.where(action: "resident_switched_off_by_roll", auditable: @agent)
  end

  # 16 Dec: a deadlock on the last write of a roll that had passed every
  # check switched a healthy resident off and told its people so.
  [ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout].each do |error|
    test "a #{error.name.demodulize} on a verified roll's last write keeps the resident on, on the new image" do
      resident = resident_whose_restore_fails(error, times: 1)
      Agent.stub(:find, resident) do
        verified_roll { assert_equal "healthy", run_script.fetch("result") }
      end
      @agent = Agent.find_by!(id: @agent.id)
      assert @agent.active?
      assert_not @agent.paused?
      assert_equal "fixture:new", @agent.container_image, "the rollback took the image with it; the retry writes it back"
      assert_nil @agent.runtime_roll_started_at
      assert_empty switched_off_notices
    end
  end

  test "a restore write that keeps failing past its tries fails the roll as before" do
    resident = resident_whose_restore_fails(ActiveRecord::Deadlocked, times: 99)
    Agent.stub(:find, resident) do
      verified_roll { assert_raises(StandardError) { run_script } }
    end
    @agent = Agent.find_by!(id: @agent.id)
    assert_not @agent.active?
    assert @agent.paused?
    assert_equal "fixture:new", @agent.container_image
    assert_nil @agent.runtime_roll_started_at
    assert_equal 1, switched_off_notices.count
  end

  test "a dispatch that raises after a verified roll is reported, not a switch-off" do
    reported = []
    Rails.error.stub(:report, ->(error, **) { reported << error }) do
      ResidentTurnDispatchJob.stub(:perform_later, -> { raise "fixture queue down" }) do
        verified_roll do
          result = run_script
          assert_equal "healthy", result.fetch("result")
          assert_equal "RuntimeError", result.fetch("dispatch_error")
        end
      end
    end
    assert_equal ["fixture queue down"], reported.map(&:message)
    assert @agent.reload.active?
    assert_not @agent.paused?
    assert_equal "fixture:new", @agent.container_image
    assert_empty switched_off_notices
  end

  test "a dispatch that is not enqueued after a verified roll is reported, not a switch-off" do
    reported = []
    Rails.error.stub(:report, ->(error, **) { reported << error }) do
      ResidentTurnDispatchJob.stub(:perform_later, false) do
        verified_roll do
          result = run_script
          assert_equal "healthy", result.fetch("result")
          assert_equal "not enqueued", result.fetch("dispatch_error")
        end
      end
    end
    assert_equal 1, reported.size
    assert @agent.reload.active?
    assert_empty switched_off_notices
  end

  test "a healthy roll's receipt carries no dispatch_error" do
    verified_roll { assert_not run_script.key?("dispatch_error") }
  end

  # Mira on #1387: after the restore commits, nothing may switch the
  # resident off, not a reporter that raises nor the pipe the receipt goes to.
  test "a reporter that raises keeps the dispatch_error and the resident on" do
    Rails.error.stub(:report, ->(*, **) { raise "fixture reporter down" }) do
      ResidentTurnDispatchJob.stub(:perform_later, false) do
        verified_roll do
          assert_equal "not enqueued", run_script.fetch("dispatch_error")
        end
      end
    end
    assert @agent.reload.active?
    assert_not @agent.paused?
    assert_empty switched_off_notices
  end

  test "a broken pipe at the receipt after a committed roll never switches the resident off" do
    main = TOPLEVEL_BINDING.receiver
    main.stub(:puts, ->(*) { raise Errno::EPIPE }) do
      verified_roll do
        assert_raises(Errno::EPIPE) { load Rails.root.join("ops/deploy/roll-resident.rb") }
      end
    end
    assert @agent.reload.active?
    assert_not @agent.paused?
    assert_equal "fixture:new", @agent.container_image
    assert_nil @agent.runtime_roll_started_at
    assert_empty switched_off_notices
  end

end
