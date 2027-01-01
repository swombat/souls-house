require "test_helper"

# What each period's recurring run asks residents to look back on, at the
# times config/recurring.yml fires it (UTC). The daily run, the fan-out and
# retries are in ExternalAgentMemoryAggregationAgentJobTest.
class ExternalAgentMemoryAggregationJobTest < ActiveJob::TestCase

  test "Monday's weekly run asks for the week that has just ended" do
    assert_freezes "weekly", at: Time.utc(2026, 6, 1, 2, 30), target: "2026-05-25"
  end

  test "the run on the 1st asks for the month that has just ended, across a year end" do
    assert_freezes "monthly", at: Time.utc(2027, 1, 1, 3, 0), target: "2026-12"
  end

  test "a weekly run started by hand midweek still names a Monday, and a misspelt period is refused" do
    assert_freezes "weekly", at: Time.utc(2026, 6, 4, 12), target: "2026-05-25"
    assert_raises(ArgumentError) { ExternalAgentMemoryAggregationJob.perform_now("wekly") }
  end

  test "only running residents that can be reached are asked, minutes apart" do
    awake = agents(:research_assistant)
    other = agents(:code_reviewer)
    [ awake, other ].each { |agent| agent.update_columns(runtime: "external", trigger_bearer_token: "tr_valid", active: true, paused: false) }
    assert_empty [ awake, other ] - ExternalAgentMemoryAggregationJob.aggregatable_agents

    [ { active: false }, { runtime: "offline" }, { trigger_bearer_token: nil } ].each do |gone|
      before = other.attributes.slice(*gone.keys.map(&:to_s))
      other.update_columns(gone)
      asked = ExternalAgentMemoryAggregationJob.aggregatable_agents
      assert_includes asked, awake
      assert_not_includes asked, other, gone.inspect
      other.update_columns(before)
    end

    offsets = (1..50).map { |id| ExternalAgentMemoryAggregationJob.offset_for(Agent.new(id: id)) }
    assert_operator offsets.max - offsets.min, :>, 15.minutes
    assert_operator offsets.max, :<, 20.minutes
  end

  private

  def assert_freezes(period, at:, target:)
    travel_to at do
      assert_enqueued_with(job: ExternalAgentMemoryAggregationJob, args: [ period, target ]) do
        ExternalAgentMemoryAggregationJob.perform_now(period)
      end
    end
  end

end
