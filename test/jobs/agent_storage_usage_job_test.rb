require "test_helper"

class AgentStorageUsageJobTest < ActiveJob::TestCase

  test "stores a measurement without changing runtime or waking the agent" do
    agent = agents(:research_assistant)
    agent.update_columns(runtime: "offline")
    service = Minitest::Mock.new
    service.expect(:call, { status: "measured", bytes: 4096 })
    Agents::StorageUsage.stub(:new, ->(_agent) { service }) do
      AgentStorageUsageJob.perform_now(agent.id)
    end
    assert_equal "offline", agent.reload.runtime
    assert_equal 4096, agent.storage_usage["bytes"]
    service.verify
  end

  test "the per-home lock outlasts the longest walk (#1200)" do
    # Mira's 215 GB home took 301.5 s, past the old 300 s budget; both walks
    # now have room for it, and the lock must cover both to their limits.
    assert_operator Agents::StorageUsage::DU_SECONDS, :>=, 2.5 * 301.5
    assert_operator Agents::StorageUsage::CACHE_SECONDS, :>, 301.5
    assert_operator AgentStorageUsageJob.concurrency_duration, :>, Agents::StorageUsage::MAX_CALL_SECONDS.seconds
  end

  test "deleted agents are ignored" do
    Agents::StorageUsage.stub(:new, ->(*) { flunk "must not measure missing agent" }) do
      assert_nil AgentStorageUsageJob.perform_now(-1)
    end
  end

  test "periodic collector queues hosted agents only" do
    agent, unhosted = agents(:research_assistant), agents(:code_reviewer)
    agent.update_columns(runtime: "offline", uuid: SecureRandom.uuid)
    unhosted.update_columns(runtime: "visiting", uuid: SecureRandom.uuid)
    assert_enqueued_with(job: AgentStorageUsageJob, args: [ agent.id ]) do
      CollectAgentStorageUsageJob.perform_now
    end
    jobs = enqueued_jobs.select { |job| job[:job] == AgentStorageUsageJob }
    assert_equal 1, jobs.size
  end

  test "periodic collector spaces residents out instead of measuring all at once" do
    first, second = agents(:research_assistant), agents(:code_reviewer)
    [ first, second ].each { |agent| agent.update_columns(runtime: "offline", uuid: SecureRandom.uuid) }
    freeze_time do
      CollectAgentStorageUsageJob.perform_now
      times = enqueued_jobs.select { |job| job[:job] == AgentStorageUsageJob }.map { |job| job[:at] || Time.current.to_f }.sort
      assert_equal 2, times.size
      assert_in_delta CollectAgentStorageUsageJob::SPACING.to_f, times.last - times.first, 0.01
    end
  end

  test "collector runs daily, before the 04:40 storage sample keeps its history" do
    schedule = YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true)
    entries = schedule.values.grep(Hash).filter_map { |env| env["agent_storage_usage"] }
    assert entries.any?
    assert entries.all? { |entry| entry["schedule"] == "every day at 4:15am" }
  end

  # Alanis and Janis failed the host walk on "ownership" every night (#1135):
  # their volumes are on their own VMs, which their runners walk.
  test "periodic collector sends a VM resident to its runner's walk, and spaces only the host walks" do
    vm, host, other = agents(:research_assistant), agents(:code_reviewer), agents(:with_save_memory_tool)
    [ vm, host, other ].each { |agent| agent.update_columns(runtime: "offline", uuid: SecureRandom.uuid, home_storage_requested_at: nil) }
    AgentPlacement.create!(agent: vm, backend: "hetzner_cloud", state: "ready", provider_server_id: 4242)
    freeze_time do
      CollectAgentStorageUsageJob.perform_now
      host_jobs = enqueued_jobs.select { |job| job[:job] == AgentStorageUsageJob }
      assert_equal [ host.id, other.id ].sort, host_jobs.map { |job| job[:args].first }.sort
      times = host_jobs.map { |job| job[:at] || Time.current.to_f }.sort
      assert_in_delta CollectAgentStorageUsageJob::SPACING.to_f, times.last - times.first, 0.01
      home_jobs = enqueued_jobs.select { |job| job[:job] == AgentHomeStorageJob }
      assert_equal [ vm.id ], home_jobs.map { |job| job[:args].first }
    end
  end

  test "the host walk leaves a VM resident's reading alone" do
    agent = agents(:research_assistant)
    agent.update_columns(runtime: "offline", storage_usage: {})
    AgentPlacement.create!(agent:, backend: "hetzner_cloud", state: "ready", provider_server_id: 4242)
    Agents::StorageUsage.stub(:new, ->(*) { flunk "must not walk a VM resident on the house host" }) do
      AgentStorageUsageJob.perform_now(agent.id)
    end
    assert_equal({}, agent.reload.storage_usage)
  end

end
