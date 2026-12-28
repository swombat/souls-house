require "test_helper"

# A resident whose hooks are broken is told at the start of its turn (YXQWOe).
# Read through the notices section, which is what a resident reads.
class HookProblemLineTest < ActiveSupport::TestCase

  setup do
    @agent = agents(:research_assistant)
    @agent.update!(hook_expectations: {})
    @clock = 2.days.ago
    finish(%w[session_start])
  end

  test "three broken runs in a row tell the resident what is wrong; two say nothing" do
    2.times { finish([]) }
    assert_nil line
    finish([])
    assert_includes line, "no wake (session_start) hook is configured."
    assert_includes line, "switch the event off"
    assert_includes line, "checking that every hook you still want for that event is healthy"
    assert_includes line, "set the event to `expected` again"
    assert_not_includes line, "stop this line"
  end

  test "one clean run of its own ends it" do
    3.times { finish([]) }
    finish(%w[session_start], agent: agents(:code_reviewer))
    assert line
    finish(%w[session_start])
    assert_nil line
  end

  test "switching the event off ends it at once, for runs outside conversations too" do
    3.times { finish([]) }
    @agent.set_hook_expectation!("session_start", "off", source: "resident")
    assert_nil line
  end

  # #1506: Alanis replaced her wake hook and the line kept naming the old one.
  test "expecting the event again forgets a replaced hook and keeps watching the new one" do
    3.times { finish(%w[session_start], prefix: "new") }
    assert_includes line, "house-session_start"
    assert_includes line, "set the event to `expected` again"
    @agent.set_hook_expectation!("session_start", "expected", source: "resident")
    assert_nil line
    finish(%w[session_start], prefix: "new")
    3.times { finish(%w[session_start], prefix: "other") }
    assert_includes line, "new-session_start"
    assert_not_includes line, "house-session_start"
  end

  test "switching off one of two broken events leaves the other" do
    finish(%w[session_start stop])
    3.times { finish([]) }
    @agent.set_hook_expectation!("session_start", "off", source: "resident")
    assert_includes line, "The latest: no stop hook is configured."
  end

  test "runs that reported nothing, or whose hook list couldn't be read, count neither way" do
    2.times { finish([]) }
    finish(nil)
    finish([], status: "error")
    assert_nil line
    finish([])
    assert_includes line, "no wake (session_start) hook is configured"
  end

  test "only the ten newest finished runs are read: seven silent ones leave the line, the eighth drops it" do
    3.times { finish([]) }
    7.times { finish(nil) }
    assert line
    finish(nil)
    assert_nil line
  end

  # Mira, #1420: the runs were fine when they ran.
  test "an event expected only since is described as a mismatch now, not as past problems" do
    @agent.agent_runtime_interactions.delete_all
    @agent.update!(hook_expectations: {})
    3.times { finish([]) }
    assert_nil line
    @agent.set_hook_expectation!("session_start", "expected", source: "owner")
    assert_includes line, "don't match what the house expects of your runs now"
    assert_empty @agent.agent_runtime_interactions.where.not(hook_warning: nil)
  end

  test "an error is reported and the resident still gets its notices" do
    3.times { finish([]) }
    HookPresence.stub(:new, ->(_run) { raise "boom" }) do
      assert_error_reported(RuntimeError) { assert_nil line }
    end
  end

  test "a resident held to no hooks costs no runs query" do
    @agent.update!(hook_expectations: {})
    assert_no_queries_match(/agent_runtime_interactions/) { assert_nil HookProblemLine.for(@agent) }
  end

  private

  def line
    Notices::Renderer.section_for(@agent.reload).to_s.lines.find { |text| text.include?("[your Chaos hooks") }
  end

  def finish(events, status: "ok", agent: @agent, prefix: "house")
    @clock += 10.minutes
    travel_to(@clock) do
      hooks = events && { "status" => status, "reason" => ("timed out" unless status == "ok"), "runs_reported" => false, "runs" => [],
        "hooks" => events.map { |event| { "id" => "#{prefix}-#{event}", "event" => event, "enabled" => true, "approved" => true, "inactive_reason" => nil } } }
      run = AgentRuntimeInteraction.create!(agent: agent, trigger_kind: "manual", session_id: SecureRandom.hex(4),
        endpoint_url: "https://runtime.example.test", started_at: Time.current)
      run.record_result!(status: 200, body: { "status" => "ok", "returncode" => 0, "telemetry" => { "hooks" => hooks }.compact })
    end
  end

end
