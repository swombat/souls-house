require "test_helper"
require "webmock/minitest"

# One quiet turn before a sitting ends (jNzkVj, YmKzLj).
class QuietWakeTest < ActiveSupport::TestCase

  include ActiveJob::TestHelper

  setup do
    @agent = agents(:research_assistant)
    @agent.update!(runtime: "external", uuid: SecureRandom.uuid_v7, endpoint_url: "https://agent.example.com",
      trigger_bearer_token: "tr_valid", health_state: "healthy", consecutive_health_failures: 0,
      persistent_session: true, session_idle_timeout_minutes: 45)
    @chat = @agent.account.chats.new(model_id: "openrouter/auto", title: "Reading together", manual_responses: true)
    @chat.agent_ids = [ @agent.id ]
    @chat.save!
    # Seated well before the sitting whose quiet is being measured.
    ChatAgent.where(chat: @chat, agent: @agent).update_all(created_at: 1.day.ago)
    @session_id = ResidentFallback::Lane.session_id(@agent, @chat, fallback: false)
    @seen = @chat.messages.create!(role: "user", user: users(:user_1), content: "Shall we stop here?", suppress_automatic_dispatch: true)
    @selection = Agents::ModelSelection.for(@agent, chat: @chat)
    stub_health
  end

  def stub_health(capabilities: [ "quiet_note" ])
    body = { status: "ok" }
    body[:capabilities] = capabilities if capabilities
    stub_request(:get, "https://agent.example.com/health").to_return(status: 200, body: body.to_json)
  end

  def stub_trigger
    stub_request(:post, "https://agent.example.com/trigger")
      .to_return(status: 200, body: { status: "ok", returncode: 0, stdout: "[quiet wake: nothing left]", stderr: "",
        quiet_wake: { outcome: "nothing" } }.to_json)
  end

  def deliver(source, now) = ResidentTurn.stub(:enabled?, false) { QuietWake.deliver(source, now: now) }

  def turn(finished:, **attributes)
    AgentRuntimeInteraction.create!({ agent: @agent, chat: @chat, trigger_kind: "conversation", session_id: @session_id,
      chaos_session_id: "chaos-1", runtime_status: "ok", transport_status: 200, provider: @selection.provider, model: @selection.model,
      provider_auth_mode: "oauth_account", last_included_message_id: @seen.id,
      started_at: (finished || Time.current) - 1.minute, finished_at: finished }.merge(attributes))
  end

  test "a sitting is due from forty minutes of quiet until its idle limit, and only its newest turn" do
    now = Time.current
    early = turn(finished: now - 39.minutes)
    assert_empty QuietWake.due(now)

    early.update_columns(finished_at: now - 40.minutes)
    assert_equal [ early.id ], QuietWake.due(now).pluck(:id)

    early.update_columns(finished_at: now - 45.minutes)
    assert_empty QuietWake.due(now), "past the limit the runtime would retire the session, not resume it"

    early.update_columns(finished_at: now - 41.minutes)
    later = turn(finished: now - 2.minutes)
    assert_empty QuietWake.due(now), "a newer turn on the session starts the quiet again"
    later.destroy!

    { failed: { runtime_status: "error" }, telegram: { trigger_kind: "telegram" }, unmapped: { chaos_session_id: nil } }.each do |name, change|
      early.update_columns(change)
      assert_empty QuietWake.due(now), name.to_s
      early.update_columns(runtime_status: "ok", trigger_kind: "conversation", chaos_session_id: "chaos-1")
    end

    [ { quiet_wake_off_at: now }, { persistent_session: false }, { paused: true }, { session_idle_timeout_minutes: 10 }, { session_idle_timeout_minutes: 0 } ].each do |change|
      before = @agent.attributes.slice(*change.keys.map(&:to_s))
      @agent.update_columns(change)
      assert_empty QuietWake.due(now), change.inspect
      @agent.update_columns(before)
    end
    assert_equal [ early.id ], QuietWake.due(now).pluck(:id)

    # A long idle limit still gets its wake five minutes short of it; past a day it gets none.
    @agent.update_columns(session_idle_timeout_minutes: 600)
    early.update_columns(started_at: now - 597.minutes, finished_at: now - 596.minutes)
    assert_equal [ early.id ], QuietWake.due(now).pluck(:id)
    @agent.update_columns(session_idle_timeout_minutes: 1500)
    early.update_columns(started_at: now - 1497.minutes, finished_at: now - 1496.minutes)
    assert_empty QuietWake.due(now)
  end

  test "the wake resumes the same session with the question, records no chat, and is not sent twice" do
    now = Time.current
    source = turn(finished: now - 41.minutes)
    @chat.messages.create!(role: "user", user: users(:user_1), content: "One more thought.", suppress_automatic_dispatch: true)
    @chat.messages.create!(role: "assistant", agent: @agent, content: "My own later post.")
    sent = nil
    stub_request(:post, "https://agent.example.com/trigger").with { |request| sent = JSON.parse(request.body) }
      .to_return(status: 200, body: { status: "ok", returncode: 0, stdout: "[quiet wake: nothing left]", stderr: "",
        quiet_wake: { outcome: "nothing" } }.to_json)

    recorded = deliver(source, now)

    assert_equal "quiet_note", sent["trigger_kind"]
    assert_equal @session_id, sent["session_id"]
    assert_equal true, sent["persistent_session"]
    assert_equal @selection.model, sent["model"]
    assert_nil sent["runtime_session_generation"]
    assert_equal "oauth_account", sent["auth_mode"]
    assert_nil sent["activity"], "what the resident says here is not narrated to the house"
    assert_nil sent["request_delta"]
    request = sent["request"]
    assert request.start_with?("It's been quiet here for 40 minutes. Want to leave yourself a note for next time? Nothing is fine.")
    assert_includes request, "1 reply since your turn, if you want to read it"
    assert_not_includes request, "One more thought", "the replies are offered, never shown"
    assert_includes request, "your final reply is saved unencrypted in your home, included in backups, and kept in the session transcript. " \
      "The house gets only whether you left a note."
    assert_includes request, "whoever runs the server your home is on, or holds its backups, could read it"
    assert_no_match(/only you/i, request)
    assert_includes request, "soulshouse-quiet-wake off"
    assert_no_match(/last chance|another reminder|session is ending|closing/i, request)

    assert_equal "quiet_note", recorded.trigger_kind
    assert_nil recorded.chat_id
    assert_equal @chat.to_param, recorded.conversation_obfuscated_id
    assert_equal "ok", recorded.reload.runtime_status
    assert_empty QuietWake.due(now), "the wake is the newest run on the session"
    assert_nil ResidentTurn.stub(:enabled?, false) { QuietWake.deliver(source, now: now) }
    assert_requested :post, "https://agent.example.com/trigger", times: 1
  end

  # Reed (YWdRzZ): the wake is recorded without a chat, so the room has to be
  # told it holds the session, or a message meanwhile runs into a busy one.
  test "a message during the wake waits for it, and the wake ending releases what was held" do
    now = Time.current
    source = turn(finished: now - 41.minutes)
    assert_not @chat.agent_response_active?(@agent)
    during = nil
    stub_request(:post, "https://agent.example.com/trigger").with { |_request|
      during = [ @chat.agent_response_active?(@agent), @chat.agent_must_wait?(@agent) ]
      true
    }.to_return(status: 200, body: { status: "ok", returncode: 0, stdout: "[quiet wake: nothing left]", stderr: "",
      quiet_wake: { outcome: "nothing" } }.to_json)

    recorded = nil
    assert_enqueued_with(job: PendingWakeJob, args: [ @chat.id, @agent.id ]) { recorded = deliver(source, now) }

    assert_equal [ true, true ], during, "the room sees the resident as responding while the wake runs"
    assert recorded.reload.finished_at
    assert_not @chat.agent_response_active?(@agent), "and as free once it has finished"

    other = @agent.account.chats.new(model_id: "openrouter/auto", title: "Elsewhere", manual_responses: true)
    other.agent_ids = [ @agent.id ]
    other.save!
    recorded.update_columns(finished_at: nil, started_at: Time.current)
    assert @chat.agent_response_active?(@agent)
    assert_not other.agent_response_active?(@agent), "a wake holds its own conversation only"
  end

  test "no wake for an archived conversation, a resident who has left it, or another lane's session" do
    now = Time.current
    source = turn(finished: now - 41.minutes)
    stub_request(:post, "https://agent.example.com/trigger")

    @chat.archive!
    assert_nil QuietWake.deliver(source, now: now)
    @chat.unarchive!

    source.update_columns(session_id: ResidentFallback::Lane.session_id(@agent, @chat, fallback: true))
    assert_nil QuietWake.deliver(source, now: now)
    source.update_columns(session_id: @session_id)

    ChatAgent.where(chat: @chat, agent: @agent).delete_all
    assert_nil QuietWake.deliver(source, now: now)
    assert_not_requested :post, "https://agent.example.com/trigger"
  end

  test "a runtime that does not say it knows the quiet wake is never sent one" do
    now = Time.current
    source = turn(finished: now - 41.minutes)
    stub_trigger

    stub_health(capabilities: nil)
    assert_nil deliver(source, now), "a runtime from before the kind existed"
    stub_health(capabilities: [ "something_else" ])
    assert_nil deliver(source, now)
    stub_request(:get, "https://agent.example.com/health").to_return(status: 200, body: "not json")
    assert_nil deliver(source, now)
    stub_request(:get, "https://agent.example.com/health").to_timeout
    assert_nil deliver(source, now)

    assert_not_requested :post, "https://agent.example.com/trigger"
    assert_equal 0, AgentRuntimeInteraction.where(trigger_kind: "quiet_note").count, "and nothing is recorded as sent"
    assert_equal [ source.id ], QuietWake.due(now).pluck(:id), "the sitting stays due for a runtime that learns it in time"
  end

  test "what changed while the runtime was being readied stops the wake" do
    now = Time.current
    stub_trigger
    changes = {
      "a real turn started" => -> { turn(finished: nil, runtime_status: nil, transport_status: nil, started_at: Time.current) },
      "the resident turned quiet wakes off" => -> { @agent.answer_quiet_wake!("off") },
      "the resident's seat was removed" => -> { ChatAgent.where(chat: @chat, agent: @agent).delete_all },
      "the resident's seat was removed and given again" => -> {
        ChatAgent.where(chat: @chat, agent: @agent).delete_all
        ChatAgent.create!(chat: @chat, agent: @agent)
      },
      "the conversation was archived" => -> { @chat.archive! }
    }
    changes.each do |name, change|
      source = turn(finished: now - 41.minutes)
      # The health check is the last thing before the wake is reserved.
      changed = false
      stub_request(:get, "https://agent.example.com/health").to_return do
        change.call
        changed = true
        { status: 200, body: { status: "ok", capabilities: [ "quiet_note" ] }.to_json }
      end
      assert_nil deliver(source, now), name
      assert changed, "#{name}: the change must have been made, after the first check"
      assert_equal 0, AgentRuntimeInteraction.where(trigger_kind: "quiet_note").count, name

      AgentRuntimeInteraction.where(agent: @agent).delete_all
      @agent.answer_quiet_wake!("on")
      @chat.reload.unarchive! if @chat.archived?
      ChatAgent.where(chat: @chat, agent: @agent).delete_all
      ChatAgent.create!(chat: @chat, agent: @agent, created_at: 1.day.ago)
    end
    assert_not_requested :post, "https://agent.example.com/trigger"
  end

  test "the wake carries the conversation's freshness generation and its selected effort" do
    now = Time.current
    source = turn(finished: now - 41.minutes)
    ChatAgent.where(chat: @chat, agent: @agent).update_all(runtime_freshness_generation: 3)
    sent = nil
    stub_request(:post, "https://agent.example.com/trigger").with { |request| sent = JSON.parse(request.body) }
      .to_return(status: 200, body: { status: "ok", returncode: 0, quiet_wake: { outcome: "nothing" } }.to_json)

    assert deliver(source, now)
    assert_equal 3, sent["runtime_session_generation"]
    expected = @selection.reasoning_effort
    if expected.present? && expected != "default"
      assert_equal expected, sent["reasoning_effort"]
    else
      assert_nil sent["reasoning_effort"]
    end
  end

  test "no wake when the conversation would now run on another model than the sitting did" do
    now = Time.current
    source = turn(finished: now - 41.minutes, model: "some-earlier-model")
    stub_trigger
    assert_nil deliver(source, now)
    assert_not_requested :post, "https://agent.example.com/trigger"
  end

  test "an archived or discarded conversation is not swept at all" do
    now = Time.current
    source = turn(finished: now - 41.minutes)
    assert_equal [ source.id ], QuietWake.due(now).pluck(:id)
    @chat.archive!
    assert_empty QuietWake.due(now)
    assert_no_enqueued_jobs(only: QuietWakeJob) { QuietWakeSweepJob.perform_now }
  end

  test "the sweep enqueues one job per due sitting" do
    source = turn(finished: 41.minutes.ago)
    assert_enqueued_with(job: QuietWakeJob, args: [ source.id ]) { QuietWakeSweepJob.perform_now }
  end

end
