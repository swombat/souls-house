require "test_helper"

class SiteDashboardTest < ActiveSupport::TestCase

  setup do
    # Daily series are keyed on now.to_date; several tests read .last.
    # Helper default at: 1.hour.ago between 00:00 and 01:00 UTC lands in
    # yesterday's bucket, so today's .last is empty. Pin midday UTC.
    travel_to Time.current.utc.change(hour: 12, min: 0, sec: 0)
    @public_agent = agents(:research_assistant)
    @founding_agent = agents(:other_account_agent)
    @founding_agent.account.update!(founding: true)
  end

  teardown { travel_back }

  test "stones count all accounts and withdrawn publications while retired names still consume capacity" do
    chat = @public_agent.account.chats.create!(title: "Stone stats", model_id: "openrouter/auto")
    old = Stone.create!(chat: chat, created_at: 30.weeks.ago)
    recent = Stone.create!(chat: @founding_agent.account.chats.create!(title: "Stones", model_id: "openrouter/auto"),
      created_at: 1.hour.ago, withdrawn_at: Time.current)
    deleted = Stone.create!(chat: old.chat)
    [ old, recent, deleted ].each { |stone| StoneAddress.reserve!(stone: stone) }
    deleted.delete

    data = SiteDashboard.new.call[:stones]
    assert_equal Stone.unscoped.count, data[:total]
    assert_equal 26, data[:weeks].size
    assert_equal 1, data[:created].first
    assert_equal 2, data[:created].last
    assert_equal 2, data[:namespace][:used]
    assert_equal 1, data[:namespace][:retired]
    assert_equal 3, data[:namespace][:reserved]
    assert_equal 16_777_216, data[:namespace][:capacity]
    assert_in_delta 3.fdiv(16_777_216) * 100, data[:namespace][:percent], 1e-10
  end

  test "empty stone namespace reports zero usage" do
    data = SiteDashboard.new.call[:stones]
    assert_equal 0, data[:namespace][:used]
    assert_equal 0, data[:namespace][:reserved]
    assert_equal 0, data[:namespace][:retired]
    assert_equal 0.0, data[:namespace][:percent]
  end

  def interaction(agent, kind: "conversation", status: "ok", at: 1.hour.ago, **attributes)
    AgentRuntimeInteraction.create!(
      agent:, trigger_kind: kind, started_at: at, finished_at: at + 5.seconds, runtime_status: status,
      requested_by: "test", session_id: SecureRandom.hex(4), **attributes
    )
  end

  def priced(**attributes)
    { model: "anthropic/claude-opus-5.5", provider: "anthropic", telemetry_schema_version: 1,
      usage_scope: "trigger", uncached_input_tokens: 1_000_000, cache_creation_input_tokens: 0,
      cache_read_input_tokens: 0, output_tokens: 0 }.merge(attributes)
  end

  test "founding accounts stay out of growth counts" do
    data = SiteDashboard.new.call
    assert_not_includes Agent.where(account_id: Account.where(founding: false)).pluck(:id), @founding_agent.id
    assert_equal Agent.active.where.not(account_id: @founding_agent.account_id).count, data[:headline][:residents][:value]
    assert_equal Account.where(founding: false).count, data[:headline][:accounts][:value]
    assert_equal 1, data[:headline][:founding][:accounts]
    assert_equal [ @founding_agent.account.to_param ], data[:founding].map { |row| row[:id] }
  end

  test "latest sign-ups name the newest humans with their residents' activity" do
    owner = @public_agent.account.memberships.find_by!(role: "owner").user
    # Fixtures are stamped in real time, not the pinned midday, so be newer than all of them.
    owner.update_columns(created_at: User.maximum(:created_at) + 1.minute)
    interaction(@public_agent)
    interaction(@public_agent, kind: "wake", at: 3.days.ago)
    interaction(@public_agent, at: 20.days.ago)
    interaction(@public_agent, at: 60.days.ago)

    signups = SiteDashboard.new.call[:latest_signups]
    assert_operator signups.size, :<=, SiteDashboard::LATEST_SIGNUPS
    assert_equal User.order(created_at: :desc, id: :desc).limit(SiteDashboard::LATEST_SIGNUPS).pluck(:email_address),
                 signups.map { |row| row[:email] }
    newest = signups.first
    assert_equal owner.email_address, newest[:email]
    resident = newest[:residents].find { |row| row[:name] == @public_agent.name }
    assert resident, "the owner's resident is listed"
    assert_equal 2, resident[:turns_7d]
    assert_equal 3, resident[:turns_30d]
    assert_equal 2, resident[:conversation_turns_30d]
    assert_equal 4, resident[:turns_total]
    assert_equal 1.hour.ago.iso8601, resident[:last_turn_at]
  end

  test "latest sign-ups do not credit a member with the residents of an account they only joined" do
    owner = @public_agent.account.memberships.find_by!(role: "owner").user
    joiner = User.where.not(id: @public_agent.account.memberships.select(:user_id)).first!
    joiner.update_columns(created_at: 1.minute.ago)
    @public_agent.account.update_columns(account_type: Account.account_types[:team], granted_plan: "partners")
    Membership.create!(account: @public_agent.account, user: joiner, role: "member", confirmed_at: Time.current)

    signups = SiteDashboard.new.call[:latest_signups]
    row = signups.find { |signup| signup[:email] == joiner.email_address }
    assert row, "the joiner is among the newest sign-ups"
    assert_includes row[:accounts], { id: @public_agent.account.to_param, name: @public_agent.account.name, role: "member" }
    assert_not_includes row[:residents].map { |resident| resident[:name] }, @public_agent.name
    assert_not_equal owner.id, joiner.id
  end

  test "failure rate counts errors and timeouts among finished turns" do
    interaction(@public_agent)
    interaction(@public_agent, status: "error")
    interaction(@founding_agent, status: "timeout", kind: "wake")
    interaction(@founding_agent, at: 10.days.ago, status: "error")

    reliability = SiteDashboard.new.call[:reliability]
    assert_equal 3, reliability[:turns_finished]
    assert_equal 2, reliability[:turns_failed]
    assert_in_delta 0.6667, reliability[:failure_rate], 0.001
    assert_equal({ "conversation" => 1, "wake" => 1 }, reliability[:failures_by_kind])
  end

  test "activity splits channels and keeps the growth-only series separate" do
    interaction(@public_agent, kind: "wake")
    interaction(@founding_agent, kind: "wake")
    interaction(@founding_agent, kind: "memory_aggregation_daily")

    activity = SiteDashboard.new.call[:activity]
    assert_equal 2, activity[:everyone]["wake"].last
    assert_equal 1, activity[:growth]["wake"].last
    assert_equal 1, activity[:everyone]["memory"].last
    assert_equal 0, activity[:growth]["memory"].last
  end

  test "model spend is split into bands, and subscription turns are an estimate not spend" do
    interaction(@public_agent, **priced)
    interaction(@founding_agent, **priced)
    interaction(@founding_agent, **priced(provider_auth_mode: "oauth_account"))
    interaction(@public_agent, model: "unknown/model")

    costs = SiteDashboard.new.call[:costs]
    assert_in_delta 4.0, costs[:public][:api_usd], 0.001
    assert_in_delta 4.0, costs[:public][:per_active_resident_usd], 0.001
    assert_equal 1, costs[:public][:unpriced_turns]
    assert_in_delta 4.0, costs[:founding][:api_usd], 0.001
    assert_in_delta 4.0, costs[:founding][:subscription_estimate_usd], 0.001
    assert_in_delta 4.0, costs[:public][:daily_usd].last, 0.001
  end

  test "backup totals carry each resident's last good snapshot forward" do
    AgentBackupSnapshot.create!(agent: @public_agent, restic_snapshot_id: "a", size_bytes: 100, ok: true, taken_at: 40.days.ago)
    AgentBackupSnapshot.create!(agent: @founding_agent, restic_snapshot_id: "b", size_bytes: 50, ok: true, taken_at: 3.days.ago)
    AgentBackupSnapshot.create!(agent: @founding_agent, restic_snapshot_id: "c", size_bytes: 999, ok: false, taken_at: 1.hour.ago)

    data = SiteDashboard.new.call
    backups = data[:backups]
    assert_equal 150, backups[:logical_bytes]
    assert_equal 100, backups[:daily_logical_bytes].first
    assert_equal 150, backups[:daily_logical_bytes].last
    assert_equal [ @public_agent.name, @founding_agent.name ], backups[:largest].map { |row| row[:name] }
    assert data[:reliability][:oldest_open_failure_at].present?
  end

  test "failures from kinds that share a channel are summed, not overwritten" do
    2.times { interaction(@public_agent, kind: "memory_aggregation_daily", status: "error") }
    3.times { interaction(@public_agent, kind: "memory_aggregation_weekly", status: "error") }
    interaction(@public_agent, kind: "orientation", status: "error")
    interaction(@public_agent, kind: "safeguard_reclaim_offer", status: "timeout")

    assert_equal({ "memory" => 5, "other" => 2 }, SiteDashboard.new.call[:reliability][:failures_by_kind])
  end

  test "a finished turn with a recorded error and no runtime status counts as failed, a busy conflict does not" do
    interaction(@public_agent, status: nil, error_class: "Errno::ECONNREFUSED", error_message: "refused")
    interaction(@public_agent, status: nil, execution_state: "timed_out")
    interaction(@public_agent, status: "already_running", execution_state: "busy")
    interaction(@public_agent)

    reliability = SiteDashboard.new.call[:reliability]
    assert_equal 4, reliability[:turns_finished]
    assert_equal 2, reliability[:turns_failed]
    assert_equal 0.5, reliability[:failure_rate_daily].last
  end

  test "an unresolved Hetzner purchase is reported, not counted as a VM" do
    placement = AgentPlacement.create!(agent: @public_agent, backend: "hetzner_cloud", location: "nbg1")
    CloudProcurementOperation.create!(agent_placement: placement, requested_by: users(:site_admin_user),
      public_id: SecureRandom.hex(4), approval_reference: "test", location: "nbg1", server_type: "cx23",
      image_id: 1, ssh_key_ids: [ 1 ], provider_name: "resident-#{SecureRandom.hex(3)}", state: "unknown")

    placement_data = SiteDashboard.new.call[:placement]
    assert_empty placement_data[:vms]
    assert_equal({ "unknown" => 1 }, placement_data[:unresolved_procurements])
  end

  test "server section says so until the host has been sampled" do
    assert_equal({ available: false }, SiteDashboard.new.call[:server])
  end

  test "server section reads the latest host sample and ranks residents by 24h CPU" do
    HouseSample.create!(kind: "host", subject: "house", sampled_at: 2.hours.ago,
      metrics: { "cpu_percent" => 20.0, "residents" => { @public_agent.id.to_s => { "cpu" => 50.0, "mem" => 100 } } })
    HouseSample.create!(kind: "host", subject: "house", sampled_at: 5.minutes.ago,
      metrics: { "cpu_percent" => 40.0, "load_1" => 2.0, "load_5" => 1.0, "load_15" => 0.5, "cores" => 8,
                 "mem_total_bytes" => 1000, "mem_available_bytes" => 250, "disk_total_bytes" => 100, "disk_used_bytes" => 60,
                 "residents" => { @public_agent.id.to_s => { "cpu" => 10.0, "mem" => 300 },
                                  @founding_agent.id.to_s => { "cpu" => 5.0, "mem" => 50 } } })

    server = SiteDashboard.new.call[:server]
    assert server[:available]
    assert_equal 40.0, server[:cpu_percent]
    assert_equal 30.0, server[:cpu_avg_24h]
    assert_equal [ 2.0, 1.0, 0.5 ], server[:load]
    assert_equal 40.0, server[:hourly_cpu].compact.last
    assert_equal 60, server[:daily_disk_used].last
    assert_equal [ @public_agent.name, @founding_agent.name ], server[:busiest_residents].map { |row| row[:name] }
    assert_equal 30.0, server[:busiest_residents].first[:cpu]
    assert server[:busiest_residents].last[:founding]
  end

  test "storage compares disk, backed-up and stored bytes and costs the S3 share" do
    @public_agent.update_columns(runtime: Agent::HOSTED_RUNTIMES.first, storage_usage: { "status" => "measured", "bytes" => 3 * 1024**3 })
    HouseSample.create!(kind: "restic_storage", agent: @public_agent, sampled_at: 3.days.ago, metrics: { "bytes" => 1024**3, "objects" => 10 })
    HouseSample.create!(kind: "restic_storage", agent: @public_agent, sampled_at: 1.hour.ago, metrics: { "bytes" => 2 * 1024**3, "objects" => 12 })
    HouseSample.create!(kind: "pricing", sampled_at: 1.hour.ago, metrics: { "s3_usd_per_gb_month" => 0.023, "s3_region" => "eu-west-1" })

    storage = SiteDashboard.new.call[:storage]
    assert_equal 2 * 1024**3, storage[:restic_stored_bytes]
    assert_equal 12, storage[:restic_objects]
    assert_in_delta 0.05, storage[:restic_usd_per_month], 0.001
    assert_equal 3 * 1024**3, storage[:disk_bytes]
    assert_equal 1024**3, storage[:restic_daily_bytes][-4]
    assert_equal 2 * 1024**3, storage[:restic_daily_bytes].last
    assert_equal 0.0, SiteDashboard.new.call[:storage][:hetzner_eur_per_month].to_f
  end

  test "storage coverage marks missing and stale Restic readings instead of passing them off as complete" do
    other = agents(:code_reviewer)
    [ @public_agent, @founding_agent, other ].each do |agent|
      AgentBackupSnapshot.create!(agent:, restic_snapshot_id: SecureRandom.hex(3), size_bytes: 10, ok: true, taken_at: 1.day.ago)
    end
    HouseSample.create!(kind: "restic_storage", agent: @public_agent, sampled_at: 2.hours.ago, metrics: { "bytes" => 1024**3 })
    HouseSample.create!(kind: "restic_storage", agent: @founding_agent, sampled_at: 3.days.ago, metrics: { "bytes" => 2 * 1024**3 })

    storage = SiteDashboard.new.call[:storage]
    coverage = storage[:restic_coverage]
    assert_equal({ expected: 3, fresh: 1, stale: 1, missing: 1 }, coverage.slice(:expected, :fresh, :stale, :missing))
    assert_in_delta 3.days.ago.to_i, Time.iso8601(coverage[:oldest_sampled_at]).to_i, 5
    assert_equal 3 * 1024**3, storage[:restic_stored_bytes]
  end

  test "disk coverage counts residents with no measurement and old measurements" do
    hosted = Agent::HOSTED_RUNTIMES.first
    @public_agent.update_columns(runtime: hosted, storage_usage: { "bytes" => 5, "measured_at" => 20.hours.ago.iso8601 })
    @founding_agent.update_columns(runtime: hosted, storage_usage: { "bytes" => 7, "measured_at" => 2.days.ago.iso8601, "status" => "unavailable" })
    agents(:code_reviewer).update_columns(runtime: hosted, storage_usage: {})

    storage = SiteDashboard.new.call[:storage]
    assert_equal 12, storage[:disk_bytes]
    coverage = storage[:disk_coverage]
    assert_equal 1, coverage[:fresh]
    assert_equal 1, coverage[:stale]
    assert_operator coverage[:missing], :>=, 1
  end

  # The host disk total and its coverage are the house host's: a VM
  # resident's volumes are on its VM, never walked here (#1135).
  test "storage disk coverage leaves out residents on their own VMs" do
    Agent.hosted.update_all(storage_usage: {})
    @public_agent.update_columns(runtime: Agent::HOSTED_RUNTIMES.first, storage_usage: { "status" => "measured", "bytes" => 3 * 1024**3, "measured_at" => 1.hour.ago.iso8601 })
    vm = agents(:code_reviewer)
    vm.update_columns(runtime: Agent::HOSTED_RUNTIMES.first, storage_usage: { "status" => "unavailable", "failure" => "ownership" })
    AgentPlacement.create!(agent: vm, backend: "hetzner_cloud", state: "ready", provider_server_id: 4242)

    storage = SiteDashboard.new.call[:storage]
    assert_equal Agent.hosted.count - 1, storage[:disk_coverage][:expected]
    assert_equal 3 * 1024**3, storage[:disk_bytes]
  end

end
