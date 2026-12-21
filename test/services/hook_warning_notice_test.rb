require "test_helper"

# A resident's hook warning reaches the owner once it has lasted a day
# (YXQWOe). Driven by finishing runs, as HookPresence is: the thing under test
# is "Miriam's wake hook failed on 63 runs and nobody was told", not a method.
class HookWarningNoticeTest < ActiveSupport::TestCase

  include ActionMailer::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  setup do
    @agent = agents(:research_assistant)
    @agent.update!(hook_expectations: {})
    @chat = @agent.account.chats.create!(manual_responses: true, agents: [ @agent ])
    owner = @agent.account.owner
    (owner.profile || owner.build_profile).update!(timezone: "Madrid")
    @start = Time.zone.parse("2026-12-14 06:00")
    travel_to(@start - 1.hour) { finish(healthy) }
  end

  test "under the threshold nobody is mailed: four runs over two days, or five in an hour" do
    assert_no_enqueued_emails do
      4.times { |i| at(@start + (i * 16).hours) { finish(broken) } }
    end
    assert_empty notices

    @agent.agent_runtime_interactions.delete_all
    assert_no_enqueued_emails do
      5.times { |i| at(@start + 30.days + (i * 10).minutes) { finish(broken) } }
    end
    assert_empty notices
  end

  test "five warned runs across a day send exactly one email, and the next warned run sends none" do
    4.times { |i| at(@start + (i * 6).hours) { finish(broken) } }
    assert_enqueued_email_with ResidentHealthMailer, :hook_warning_open, args: ->(args) { args.first.action == HookWarningNotice::OPENED } do
      at(@start + 24.hours) { finish(broken) }
    end
    notice = notices.sole
    assert_equal 5, notice.data["count"]
    assert_equal "Chaos hooks: no wake (session_start) hook is configured.", notice.data["warning"]
    assert_equal [ "session_start" ], notice.data["events"]

    assert_no_enqueued_emails { at(@start + 30.hours) { finish(broken) } }
    assert_equal 1, notices.count
  end

  test "a clean run clears it once, with one email, and a new streak later is a new notice" do
    open_streak!
    assert_enqueued_email_with ResidentHealthMailer, :hook_warning_cleared, args: ->(args) { args.second.action == HookWarningNotice::CLEARED } do
      at(@start + 26.hours) { finish(healthy) }
    end
    assert_equal "clean_run", clearances.sole.data["reason"]
    assert_nil HookWarningNotice.open_notice(@agent)
    assert_no_enqueued_emails { at(@start + 27.hours) { finish(healthy) } }

    5.times { |i| at(@start + 3.days + (i * 6).hours) { finish(broken) } }
    assert_equal 2, notices.count
  end

  test "a clean run with no notice open sends nothing" do
    3.times { |i| at(@start + (i * 12).hours) { finish(broken) } }
    assert_no_enqueued_emails { at(@start + 40.hours) { finish(healthy) } }
    assert_empty clearances
  end

  test "the cleared email goes only where an opening email went" do
    open_streak!
    notices.sole.update!(data: notices.sole.data.merge("emailed" => false))
    assert_no_enqueued_emails { at(@start + 26.hours) { finish(healthy) } }
    assert_equal 1, clearances.count
  end

  test "a clean run between warned runs starts the count again" do
    3.times { |i| at(@start + (i * 6).hours) { finish(broken) } }
    at(@start + 13.hours) { finish(healthy) }
    assert_no_enqueued_emails do
      4.times { |i| at(@start + 14.hours + (i * 6).hours) { finish(broken) } }
    end
    assert_empty notices, "4 runs since the clean one, though 7 warned runs over 32 hours in all"
  end

  test "a run that reported no hooks neither extends a streak nor ends one" do
    4.times { |i| at(@start + (i * 6).hours) { finish(broken) } }
    at(@start + 20.hours) { finish(nil) }
    assert_empty notices
    at(@start + 24.hours) { finish(broken) }
    assert_equal 5, notices.sole.data["count"]
  end

  test "hook A failing and then hook B is one streak, quoting the newest warning" do
    expect_all
    3.times { |i| at(@start + (i * 6).hours) { finish(inventory(%w[before_turn stop])) } }
    2.times { |i| at(@start + 18.hours + (i * 6).hours) { finish(inventory(%w[session_start before_turn])) } }
    notice = notices.sole
    assert_equal 5, notice.data["count"]
    assert_equal "Chaos hooks: no stop hook is configured.", notice.data["warning"]
  end

  test "switching the event off ends the notice without an email saying it was fixed" do
    open_streak!
    assert_no_enqueued_emails do
      at(@start + 25.hours) { @agent.set_hook_expectation!("session_start", "off", source: "owner") }
    end
    cleared = clearances.sole
    assert_equal "switched_off", cleared.data["reason"]
    assert_equal [ "session_start" ], cleared.data["switched_off"]
    assert_nil HookWarningNotice.open_notice(@agent)

    assert_no_enqueued_emails { at(@start + 26.hours) { finish(broken) } }
    assert_nil @agent.agent_runtime_interactions.order(:id).last.hook_warning
    assert_equal 1, notices.count, "the stale warned runs before the switch don't reopen it"
  end

  test "switching off one of two failing events keeps the notice open, and sends nothing more" do
    at(@start - 30.minutes) { finish(inventory(%w[session_start stop])) }
    5.times { |i| at(@start + (i * 6).hours) { finish(broken, chat: nil) } }
    assert_equal %w[session_start stop], notices.sole.data["events"]
    at(@start + 25.hours) { @agent.set_hook_expectation!("session_start", "off", source: "owner") }
    assert_empty clearances, "stop is still failing"

    assert_no_enqueued_emails do
      5.times { |i| at(@start + 26.hours + (i * 6).hours) { finish(broken, chat: nil) } }
    end
    assert_equal 1, notices.count
    at(@start + 60.hours) { @agent.set_hook_expectation!("stop", "off", source: "owner") }
    assert_equal "switched_off", clearances.sole.data["reason"]
  end

  # Mira, #1420: JSON null is not SQL NULL, and HookPresence ignores it.
  test "a run whose hooks report is JSON null is not a clean run" do
    open_streak!
    assert_no_enqueued_emails { at(@start + 26.hours) { finish(:null) } }
    assert_empty clearances
    assert HookWarningNotice.open_notice(@agent)
  end

  # Mira, #1420: a finished run whose check raised must not read as clean,
  # for itself or for any later observation.
  test "a run whose hook check raised is not checked, and can't clear the notice later" do
    open_streak!
    failed = nil
    HookPresence.stub(:evaluate!, ->(_run) { raise "boom" }) do
      at(@start + 26.hours) { failed = finish(healthy, reports: false) }
    end
    assert_nil failed.reload.hook_check_warned
    assert_no_enqueued_emails { at(@start + 27.hours) { finish(nil) } }
    assert_no_enqueued_emails { at(@start + 28.hours) { HookWarningNotice.observe!(@agent) } }
    assert_empty clearances
  end

  # Reed, #1420: the boundary must survive switching the event back on.
  test "off and back to expected: a later streak still gets its own notice" do
    5.times { |i| at(@start + (i * 6).hours) { finish(broken, chat: nil) } }
    at(@start + 25.hours) { @agent.set_hook_expectation!("session_start", "off", source: "owner") }
    at(@start + 26.hours) { @agent.set_hook_expectation!("session_start", "expected", source: "owner") }

    assert_enqueued_emails 1 do
      5.times { |i| at(@start + 27.hours + (i * 6).hours) { finish(broken, chat: nil) } }
    end
    assert_equal 2, notices.count
    assert_equal 5, notices.last.data["count"]
  end

  # Reed, #1420: only the events the warning names end it when switched off.
  test "switching off an event the notice isn't about leaves it open" do
    at(@start - 30.minutes) { finish(inventory(%w[session_start stop])) }
    5.times { |i| at(@start + (i * 6).hours) { finish(inventory(%w[stop])) } }
    assert_equal [ "session_start" ], notices.sole.data["events"]
    assert_no_enqueued_emails do
      at(@start + 25.hours) { @agent.set_hook_expectation!("stop", "off", source: "owner") }
    end
    assert_empty clearances
    assert HookWarningNotice.open_notice(@agent)
  end

  # Reed, #1420: with the streak's first run gone, a clean run from before
  # the stored start doesn't clear it.
  test "a clean run older than the notice never clears it, even with its first run gone" do
    open_streak!
    AgentRuntimeInteraction.where(id: notices.sole.data["first_run_id"]).delete_all
    assert_no_enqueued_emails { at(@start + 26.hours) { HookWarningNotice.observe!(@agent) } }
    assert_empty clearances
    at(@start + 27.hours) { finish(healthy) }
    assert_equal "clean_run", clearances.sole.data["reason"]
  end

  test "a clean run with nothing open takes the fast path" do
    run = at(@start) { finish(healthy) }
    assert_no_queries_match(/FOR UPDATE|agent_runtime_interactions/) { HookWarningNotice.observe!(@agent, run: run) }
  end

  # Mira, #1420: a switch-off rewrites old chat runs' marks; that is a
  # settings edit, not a run that came back clean.
  test "a switch-off that rewrites a chat run's mark doesn't clear a notice still failing on another event" do
    at(@start - 30.minutes) { finish(inventory(%w[session_start stop])) }
    5.times { |i| at(@start + (i * 6).hours) { finish(broken) } }
    at(@start + 25.hours) { finish(inventory(%w[stop])) }
    assert_equal %w[session_start stop], notices.sole.data["events"]

    assert_no_enqueued_emails do
      at(@start + 26.hours) { @agent.set_hook_expectation!("session_start", "off", source: "owner") }
      at(@start + 27.hours) { finish(broken) }
    end
    assert_nil @agent.agent_runtime_interactions.where(chat: @chat).order(:finished_at).second_to_last.hook_warning,
               "the yellow mark moved"
    assert_empty clearances
  end

  # Mira, #1420: the boundary survives switching back on with no notice open.
  test "off and back to expected before any notice: the next warned run starts a new count" do
    4.times { |i| at(@start + (i * 8).hours) { finish(broken, chat: nil) } }
    at(@start + 25.hours) { @agent.set_hook_expectation!("session_start", "off", source: "owner") }
    at(@start + 26.hours) { @agent.set_hook_expectation!("session_start", "expected", source: "owner") }
    assert_no_enqueued_emails { at(@start + 27.hours) { finish(broken, chat: nil) } }
    assert_empty notices
  end

  # Mira, #1420: an event already off before off_at existed keeps its
  # boundary when switched back on.
  test "an entry switched off before off_at existed keeps its boundary through expected" do
    4.times { |i| at(@start + (i * 8).hours) { finish(broken, chat: nil) } }
    legacy = @agent.reload.hook_expectations.merge("session_start" => { "state" => "off", "source" => "owner", "at" => (@start + 25.hours).iso8601 })
    @agent.update_column(:hook_expectations, legacy)
    at(@start + 26.hours) { @agent.set_hook_expectation!("session_start", "expected", source: "owner") }
    assert_equal (@start + 25.hours + 1.second).iso8601(6), @agent.reload.hook_expectations.dig("session_start", "off_at")
    assert_no_enqueued_emails { at(@start + 27.hours) { finish(broken, chat: nil) } }
    assert_empty notices
  end

  test "a resident that is switched off is not reported" do
    @agent.update_column(:active, false)
    5.times { |i| at(@start + (i * 6).hours) { finish(broken) } }
    assert_empty notices
  end

  test "the email names the event, the hook card and the count, and carries no command" do
    open_streak!
    mail = ResidentHealthMailer.hook_warning_open(notices.sole)
    text = mail.text_part.body.to_s
    assert_equal [ @agent.account.owner.email_address ], mail.to
    assert_equal "#{@agent.name}'s Chaos hooks have shown a warning for a day", mail.subject
    assert_includes text, "Since 14 December 2026, 07:00 CET"
    assert_includes text, "has carried a warning: 5 runs so far. The latest warning: no wake (session_start) hook is configured."
    assert_includes text, "switch that event off in the Chaos hooks card"
    assert_includes text, "tab=settings"
    assert_includes text, "tab=interactions"
    assert_not_includes text, "hooks: Chaos hooks", "the warning's own prefix is not repeated"
    assert_includes mail.html_part.body.to_s, "no wake (session_start) hook is configured"
  end

  private

  def open_streak!
    5.times { |i| at(@start + (i * 6).hours) { finish(broken) } }
    assert_equal 1, notices.count
  end

  def notices = AuditLog.where(action: HookWarningNotice::OPENED, auditable: @agent).order(:id)
  def clearances = AuditLog.where(action: HookWarningNotice::CLEARED, auditable: @agent).order(:id)

  def at(time, &block) = travel_to(time, &block)

  def expect_all
    HookPresence::EVENTS.each { |event| @agent.set_hook_expectation!(event, "expected", source: "observed") }
  end

  def healthy = inventory(%w[session_start])
  def broken = inventory([])

  def inventory(events)
    { "status" => "ok", "runs_reported" => false, "runs" => [],
      "hooks" => events.map { |event| { "id" => "house-#{event}", "event" => event, "enabled" => true, "approved" => true,
                                        "inactive_reason" => nil, "project_scoped" => true, "has_matcher" => false } } }
  end

  # :null sends an explicit JSON null; nil leaves the key out. Errors the
  # notice reports instead of raising fail the test unless `reports` is set.
  def finish(hooks, chat: @chat, reports: true)
    run = AgentRuntimeInteraction.create!(agent: @agent, chat: chat, trigger_kind: "manual",
      session_id: "s-#{SecureRandom.hex(4)}", endpoint_url: "https://runtime.example.test", started_at: Time.current)
    telemetry = { "schema_version" => 1, "session" => { "outcome" => "resumed" } }
    telemetry["hooks"] = hooks == :null ? nil : hooks unless hooks.nil?
    record = -> { run.record_result!(status: 200, body: { "status" => "ok", "returncode" => 0, "telemetry" => telemetry }) }
    reports ? assert_no_error_reported(&record) : record.call
    run
  end

end
