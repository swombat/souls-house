require "test_helper"
require "fugit"

class EmptyServerRebootJobTest < ActiveSupport::TestCase

  # Two of these tests need a real second connection to contend for the row.
  self.use_transactional_tests = false

  Server = Struct.new(:status)
  Action = Struct.new(:id)

  # Every server is running unless told otherwise. on_reboot runs while the
  # job is asking, inside its lock.
  class FakeHetzner

    attr_reader :rebooted
    attr_accessor :on_reboot, :failing

    def initialize(off: [])
      @off = off
      @rebooted = []
    end

    def find_server(id) = Server.new(@off.include?(id) ? "off" : "running")

    def reboot_server(id)
      raise HetznerCloudClient::Error.new("locked", status: 423, code: "locked") if failing == id

      on_reboot&.call
      @rebooted << id
      Action.new(900 + id)
    end

  end

  setup do
    @last_audit_id = AuditLog.maximum(:id).to_i
    @admin = users(:site_admin_user)
    @agent = agents(:research_assistant)
    @original = @agent.attributes.slice("runtime", "runtime_ready_at", "uuid")
    @placement = AgentPlacement.create!(agent: @agent, backend: "hetzner_cloud", state: "ready",
      provider_server_id: 10, location: "fsn1")
    @home = operation!(10, agent_placement: @placement, requested_by: @admin)
    @spare = operation!(20, purpose: "spare", placement_label: "spare")
    @threads = []
    @release = Queue.new
  end

  teardown do
    # A test that failed early may have left the move paused in its locks.
    @release << true
    @threads.each { |thread| thread.join(5) }
    VmServerMove.where(agent: @agent).delete_all
    RunnerEnrollment.where(agent_placement: @placement).delete_all
    CloudProcurementOperation.where(approval_reference: "empty-reboot-test").delete_all
    @placement.delete
    @agent.update_columns(@original)
    AuditLog.where("id > ?", @last_audit_id).delete_all
  end

  test "reboots running servers with nobody on them and leaves a resident's server alone" do
    operation!(30, purpose: "move_source", placement_label: "7")
    operation!(40, purpose: "spare", placement_label: "spare", state: "needs_review")
    hetzner = FakeHetzner.new(off: [ 30 ])
    run_job(hetzner)
    assert_equal [ 20 ], hetzner.rebooted

    # Brought back to the house: still a placement purchase, and the placement
    # names no server any more.
    @placement.update!(backend: "local", provider_server_id: nil, location: nil)
    hetzner = FakeHetzner.new(off: [ 30 ])
    run_job(hetzner)
    assert_equal [ 10, 20 ], hetzner.rebooted.sort

    audit = AuditLog.where(action: "empty_server_reboot_asked").order(:id).last
    assert_equal({ "server_id" => 20, "purpose" => "spare", "action_id" => 920 }, audit.data)
    assert_equal @spare, audit.auditable
  end

  test "one server Hetzner refuses doesn't keep the next from its reboot" do
    operation!(21, purpose: "spare", placement_label: "spare")
    hetzner = FakeHetzner.new
    hetzner.failing = 20
    run_job(hetzner)
    assert_equal [ 21 ], hetzner.rebooted
  end

  test "a move that is taking the spare as the job reaches it keeps it from being rebooted" do
    entered = Queue.new
    # start! asks its gates while it holds its locks; the job meets it there.
    move = thread { start_move! { entered << true; @release.pop } }
    entered.pop
    hetzner = FakeHetzner.new
    job = thread { run_job(hetzner) }
    wait_for_blocked_backend
    @release << true
    assert move.value
    job.value

    assert_empty hetzner.rebooted
  end

  test "a move can't take the spare while its reboot is being asked for" do
    move = nil
    hetzner = FakeHetzner.new
    hetzner.on_reboot = lambda do
      move = thread { start_move! }
      wait_for_blocked_backend
      assert_empty VmServerMove.uncached { VmServerMove.where(agent: @agent).to_a }
    end
    run_job(hetzner)

    assert_equal [ 20 ], hetzner.rebooted
    assert_equal @spare.id, move.value.target_operation_id
  end

  test "runs weekly in production on a queue that has a worker" do
    entry = YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true).dig("production", "empty_server_reboot")
    assert_equal({ "class" => "EmptyServerRebootJob", "queue" => "default", "schedule" => "every sunday at 5:20am" }, entry)
    assert_equal "20 5 * * 0", Fugit.parse(entry["schedule"]).to_cron_s
  end

  private

  def run_job(hetzner)
    HetznerCloudClient.stub(:from_credentials, hetzner) { EmptyServerRebootJob.perform_now }
  end

  # The real start!, locks and all, with its gates replaced by the block.
  def start_move!(&gate)
    enrollment = RunnerEnrollment.mint!(placement: @placement, operation_id: @home.id).first
    mover = Agents::ServerMove.new(client: :unused, procurement: nil)
    mover.define_singleton_method(:checks) { |*, **| { "test" => -> { gate&.call; nil } } }
    mover.define_singleton_method(:live_enrollment) { |_placement| enrollment }
    mover.start!(@agent, target: @spare, requested_by: @admin)
  end

  def thread(&block)
    Thread.new { ActiveRecord::Base.connection_pool.with_connection(&block) }.tap do |thread|
      thread.report_on_exception = false
      @threads << thread
    end
  end

  def wait_for_blocked_backend
    Timeout.timeout(10) do
      sleep 0.02 until ActiveRecord::Base.uncached do
        # Inside a transaction (the job's own) Postgres keeps its first look.
        ActiveRecord::Base.connection.execute("SELECT pg_stat_clear_snapshot()")
        ActiveRecord::Base.connection.select_value(<<~SQL.squish)
          SELECT count(*) FROM pg_stat_activity
          WHERE datname = current_database() AND cardinality(pg_blocking_pids(pid)) > 0
        SQL
      end.positive?
    end
  end

  def operation!(server_id, **attributes)
    id = SecureRandom.hex(4)
    CloudProcurementOperation.create!({ public_id: "cpo-#{id}", approval_reference: "empty-reboot-test", server_type: "cx23",
      location: "fsn1", image_id: 1, ssh_key_ids: [ 101 ], provider_name: "souls-house-#{id}", state: "provisioned",
      provider_server_id: server_id }.merge(attributes))
  end

end
