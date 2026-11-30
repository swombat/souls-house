require "test_helper"

class StalledThreadSweeperTest < ActiveSupport::TestCase

  setup do
    @lume = agents(:research_assistant)
    @mira = agents(:code_reviewer)
    @person = users(:user_1)
    @chat = @lume.account.chats.create!(title: "Quiet room", manual_responses: true, agents: [ @lume, @mira ])
    @chat.chat_agents.update_all(created_at: 1.day.ago)
    @lume.account.update!(stalled_sweep_enabled: true)
    @now = Time.current.change(usec: 0)
  end

  test "off records nothing and asks nobody" do
    post(@lume, "Approved, merging once CI is green.", at: @now - 2.hours)

    assert_no_difference(-> { StalledThreadSweep.count }) do
      assert_equal [], sweeper(interval: nil, decide: ->(**) { flunk "off" }).call
    end
  end

  test "a quiet room is judged once per state and nothing is posted" do
    post(@person, "Please build it.", at: @now - 3.hours)
    last = post(@lume, "On it, I'll post the PR here.", at: @now - 2.hours)
    calls = 0
    decide = lambda do |state:, questions:|
      calls += 1
      assert_equal [ "can_act:1", "can_act:2", "person_holds" ], questions.keys
      { "can_act:1" => 0.9, "can_act:2" => 0.1, "person_holds" => 0.2 }
    end

    assert_no_difference(-> { Message.count }) do
      assert_no_difference(-> { AgentRuntimeInteraction.count }) do
        sweeper(decide: decide).call
        sweeper(decide: decide).call
      end
    end

    sweep = StalledThreadSweep.sole
    assert_equal 1, calls
    assert_equal last, sweep.message
    assert_equal "would_wake", sweep.outcome
    assert_equal [ @lume.name ], sweep.would_wake
    assert_equal [ @lume.to_param, @mira.to_param ], sweep.scores.pluck("agent_id")
    assert_equal 120, sweep.quiet_minutes
  end

  test "a new message makes a new state that is judged again" do
    post(@lume, "Done.", at: @now - 3.hours)
    quiet = ->(**) { { "can_act:1" => 0.1, "can_act:2" => 0.1, "person_holds" => 0.1 } }
    sweeper(decide: quiet).call
    post(@person, "Thanks, can you also check the docs?", at: @now - 1.hour)
    sweeper(decide: quiet).call

    assert_equal %w[quiet quiet], StalledThreadSweep.order(:id).pluck(:outcome)
  end

  test "rooms still inside the interval or with a run going are left alone" do
    post(@lume, "Just said this.", at: @now - 5.minutes)
    busy_room = room(@lume, "Busy", quiet_since: @now - 2.hours)
    AgentRuntimeInteraction.create!(agent: @lume, chat: busy_room, trigger_kind: "conversation", requested_by: "souls.house",
      started_at: 5.minutes.ago, execution_state: "running")

    sweeper(decide: ->(**) { flunk "nothing to judge" }).call

    assert_equal 0, StalledThreadSweep.count
  end

  test "only rooms quiet for between the interval and the interval plus the window are judged" do
    window = StalledThreadSweeper::WINDOW
    assert_equal 15.minutes, window
    post(@lume, "I'll merge once CI is green.", at: @now - 45.minutes)
    edge = room(@lume, "Edge", quiet_since: @now - 30.minutes)
    room(@lume, "Too fresh", quiet_since: @now - 29.minutes)
    room(@lume, "Too old", quiet_since: @now - 46.minutes)
    room(@lume, "Days old", quiet_since: @now - 4.days)
    decide = ->(state:, questions:) { questions.keys.index_with { 0.1 } }

    sweeper(window: window, decide: decide).call

    assert_equal [ edge, @chat ], StalledThreadSweep.order(:id).map(&:chat)
    assert_equal [ 30, 45 ], StalledThreadSweep.order(:id).pluck(:quiet_minutes)
  end

  test "by default a room quiet for two hours is left alone" do
    post(@lume, "I'll merge once CI is green.", at: @now - 2.hours)
    assert_equal [], StalledThreadSweeper.new(now: @now, interval: 30.minutes, decide: ->(**) { flunk "too old" }).call
    assert_equal 0, StalledThreadSweep.count
  end

  test "busy rooms don't use the budget: an eligible room behind twenty-five busy ones is judged" do
    25.times do |i|
      busy = room(@lume, "Busy #{i}", quiet_since: @now - 1.hour - i.minutes)
      AgentRuntimeInteraction.create!(agent: @lume, chat: busy, trigger_kind: "conversation", requested_by: "souls.house",
        started_at: 5.minutes.ago, execution_state: "running")
    end
    post(@lume, "Waiting on review.", at: @now - 3.hours)

    2.times { sweeper(decide: ->(**) { { "can_act:1" => 0.1, "can_act:2" => 0.1, "person_holds" => 0.1 } }).call }

    assert_equal [ @chat ], StalledThreadSweep.all.map(&:chat)
  end

  test "past the check cap, the next tick resumes where the last stopped instead of rechecking the same busy rooms" do
    stub_const(StalledThreadSweeper, :MAX_CHECKS_PER_TICK, 5) do
      7.times do |i|
        busy = room(@lume, "Busy #{i}", quiet_since: @now - 1.hour - i.minutes)
        AgentRuntimeInteraction.create!(agent: @lume, chat: busy, trigger_kind: "conversation", requested_by: "souls.house",
          started_at: 5.minutes.ago, execution_state: "running")
      end
      post(@lume, "Waiting on review.", at: @now - 3.hours)
      quiet = ->(**) { { "can_act:1" => 0.1, "can_act:2" => 0.1, "person_holds" => 0.1 } }

      assert_equal [], sweeper(decide: quiet).call, "the first tick spends its five checks on busy rooms"
      assert_equal [ @chat ], sweeper(decide: quiet).call.map(&:chat), "the second tick reaches the eligible room"
    end
  end

  test "only accounts that opted in are read" do
    post(@lume, "Done.", at: @now - 2.hours)
    other = agents(:other_account_agent)
    other_room = other.account.chats.create!(title: "Other account", manual_responses: true, agents: [ other ])
    other_room.chat_agents.update_all(created_at: 1.day.ago)
    other_room.messages.create!(role: "assistant", agent: other, content: "Private.").update_columns(created_at: @now - 2.hours)
    seen = []
    decide = lambda do |state:, questions:|
      seen << state[:recent_messages].pluck(:content)
      { "can_act:1" => 0.1, "can_act:2" => 0.1, "person_holds" => 0.1 }.slice(*questions.keys)
    end

    sweeper(decide: decide).call
    assert_equal [ @chat ], StalledThreadSweep.all.map(&:chat)
    assert_not_includes seen.flatten, "Private."

    @lume.account.update!(stalled_sweep_enabled: false)
    other_room.messages.create!(role: "assistant", agent: other, content: "Still private.").update_columns(created_at: @now - 1.hour)
    post(@lume, "Another.", at: @now - 1.hour)
    sweeper(decide: ->(**) { flunk "no account opted in" }).call
  end

  test "the room's last message is the snapshot's: an older timestamp inserted later doesn't hide the room" do
    newest = post(@lume, "Newest by time.", at: @now - 1.hour)
    post(@mira, "Inserted later, older timestamp.", at: @now - 2.hours)

    sweeper(decide: ->(**) { { "can_act:1" => 0.1, "can_act:2" => 0.1, "person_holds" => 0.1 } }).call

    assert_equal newest, StalledThreadSweep.sole.message
  end

  test "deleting a swept room or a swept account still works" do
    post(@lume, "Done.", at: @now - 2.hours)
    quiet = ->(**) { { "can_act:1" => 0.1, "can_act:2" => 0.1, "person_holds" => 0.1 } }
    sweeper(decide: quiet).call
    assert_difference(-> { StalledThreadSweep.count }, -1) { @chat.destroy! }

    other = agents(:other_account_agent)
    other.account.update!(stalled_sweep_enabled: true)
    swept = room(other, "Swept", quiet_since: @now - 2.hours)
    sweeper(decide: ->(**) { { "can_act:1" => 0.1, "person_holds" => 0.1 } }).call
    assert StalledThreadSweep.exists?(chat: swept)
    swept.messages.first.destroy!
    assert_not StalledThreadSweep.exists?(chat: swept)
    other.account.destroy!
    assert_not Chat.exists?(swept.id)
  end

  test "a person's hold and an inference failure are both recorded" do
    post(@lume, "Dana, archived items too, or only active ones?", at: @now - 2.hours)
    sweeper(decide: ->(**) { { "can_act:1" => 0.2, "can_act:2" => 0.1, "person_holds" => 0.9 } }).call
    assert_equal "person_holds", StalledThreadSweep.sole.outcome

    other = room(@lume, "Other", quiet_since: @now - 2.hours)
    sweeper(decide: ->(**) { raise UtilityInference::InvalidResponse, "nope" }).call
    error = StalledThreadSweep.find_by!(chat: other)
    assert_equal [ "error", "UtilityInference::InvalidResponse" ], [ error.outcome, error.error_class ]
  end

  # #1211: 30 Nov 2026, Lume's 04:30 backup skipped as busy and queued a retry
  # for 04:50:00; this check woke Lume at 04:50:03 and the retry, picked up at
  # 04:50:50, skipped again.
  test "a seated resident's backup retry due around now defers the room without a row" do
    last = post(@lume, "On it, I'll post the PR here.", at: @now - 2.hours)
    quiet = ->(**) { { "can_act:1" => 0.1, "can_act:2" => 0.1, "person_holds" => 0.1 } }

    with_retry(@lume, due: @now - 3.seconds) do
      sweeper(decide: ->(**) { flunk "the retry is due and not yet picked up" }).call
    end
    with_retry(@lume, due: @now + 4.minutes) do
      sweeper(decide: ->(**) { flunk "the retry is due within the tick" }).call
    end
    assert_equal 0, StalledThreadSweep.count, "deferred, not judged: no row"

    with_retry(@lume, due: @now + 4.minutes, pending: false) { sweeper(decide: quiet).call }
    assert_equal last, StalledThreadSweep.sole.message, "judged once the retry has run"
  end

  test "a retry far off, long overdue, or owed to someone already backed up holds nothing" do
    quiet = ->(**) { { "can_act:1" => 0.1, "can_act:2" => 0.1, "person_holds" => 0.1 } }
    post(@lume, "Waiting on review.", at: @now - 2.hours)
    judged = lambda do |due|
      StalledThreadSweep.delete_all
      with_retry(@lume, due: due) { sweeper(decide: quiet).call }
      StalledThreadSweep.exists?(chat: @chat)
    end

    assert judged.call(@now + 20.minutes), "a short turn ends well before a retry 20 minutes out"
    assert judged.call(@now - 10.minutes), "an abandoned job can't silence the room"
    assert_not judged.call(@now + 1.minute)
    AgentBackupSnapshot.create!(agent: @lume, restic_snapshot_id: "abc123", taken_at: @now - 10.minutes, ok: true)
    assert judged.call(@now + 1.minute), "a caught-up resident's retry stands down without needing it idle"
  end

  test "an unseated resident's retry doesn't hold the room" do
    post(@lume, "Done.", at: @now - 2.hours)
    outsider = agents(:other_account_agent)

    with_retry(outsider, due: @now + 1.minute) do
      sweeper(decide: ->(**) { { "can_act:1" => 0.1, "can_act:2" => 0.1, "person_holds" => 0.1 } }).call
    end

    assert_equal [ @chat ], StalledThreadSweep.all.map(&:chat)
  end

  # #1203: a room whose last message was the check's own nudge was judged,
  # built the same notice and failed Message#not_duplicate_of_last_message.
  test "a room whose last message is the check's own notice is not judged; a person typing it is" do
    post(@person, "Please build it.", at: @now - 3.hours)
    notice = @chat.messages.create!(role: "user", content: "#{StalledThreadWake::NOTICE_PREFIX} this room has been quiet " \
      "for 120 minutes, and it looks like #{@lume.name} has a step to take. Waking #{@lume.name} to pick it up or say " \
      "what's blocking.")
    notice.update_columns(created_at: @now - 2.hours)

    sweeper(decide: ->(**) { flunk "the check's own notice is not a new state" }).call
    assert_equal 0, StalledThreadSweep.count

    typed = post(@person, "#{StalledThreadWake::NOTICE_PREFIX} Lume, are you there?", at: @now - 1.hour)
    sweeper(decide: ->(**) { { "can_act:1" => 0.1, "can_act:2" => 0.1, "person_holds" => 0.1 } }).call
    assert_equal typed, StalledThreadSweep.sole.message
  end

  test "the interval setting accepts only the offered values" do
    setting = Setting.instance
    assert setting.update(stalled_sweep_minutes: 30)
    assert_equal 30.minutes, StalledThreadSweeper.interval
    assert_not setting.update(stalled_sweep_minutes: 7)
    setting.reload.update!(stalled_sweep_minutes: 0)
    assert_nil StalledThreadSweeper.interval
  end

  private

  # A wide window by default, so the other tests can use round hours; the
  # window tests pass the real one.
  def sweeper(interval: 30.minutes, window: 1.week, decide:)
    StalledThreadSweeper.new(now: @now, interval: interval, window: window, decide: decide)
  end

  def stub_const(klass, name, value)
    old = klass.const_get(name)
    klass.send(:remove_const, name)
    klass.const_set(name, value)
    yield
  ensure
    klass.send(:remove_const, name)
    klass.const_set(name, old)
  end

  def room(agent, title, quiet_since:)
    chat = agent.account.chats.create!(title: title, manual_responses: true, agents: [ agent ])
    chat.chat_agents.update_all(created_at: 1.day.ago)
    chat.messages.create!(role: "assistant", agent: agent, content: "#{title}: last word.").update_columns(created_at: quiet_since)
    chat
  end

  # A busy skip row for agent naming a retry job due at `due`; the queue
  # database isn't loaded in tests, so its one query answers from `due` and
  # whether the job is still queued.
  def with_retry(agent, due:, pending: true)
    job_id = SecureRandom.uuid
    AgentBackupSnapshot.create!(agent: agent, restic_snapshot_id: "unknown", taken_at: due - Backup::BusyRetry::WAIT,
      ok: false, stderr_tail: "#{Backup::BusyRetry::PREFIX} (Backup requires an idle resident); attempt 1 of 6, " \
      "next try in 20 minutes [retry job #{job_id}]")
    answer = ->(ids, range) { pending && range.cover?(due) ? ids & [ job_id ] : [] }
    Backup::BusyRetry.stub(:pending_between, answer) { yield }
  end

  def post(author, content, at:)
    attributes = author.is_a?(Agent) ? { role: "assistant", agent: author } : { role: "user", user: author }
    message = @chat.messages.create!(content: content, **attributes)
    message.update_columns(created_at: at, updated_at: at)
    message
  end

end
