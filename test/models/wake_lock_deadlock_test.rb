require "test_helper"

# A wake deciding whether to run locks the room, its account and the resident.
# Each test runs that decision against the other half of a deadlock Postgres
# reported in production, on two real connections (non-transactional, so the
# locks are contended).
#
# The other half never asks for those rows by name. When a transaction updates
# a row it has already written, Postgres checks all of that row's foreign keys
# again, key change or not, and each check needs FOR KEY SHARE on the parent.
# The decision's locks must let that through.
class WakeLockDeadlockTest < ActiveSupport::TestCase

  self.use_transactional_tests = false

  setup do
    @user = users(:existing_user)
    @account = accounts(:existing_user_account)
    @resident = @account.agents.create!(name: "Busy", system_prompt: "Test", runtime: "external")
    @sibling = @account.agents.create!(name: "Reviewer", system_prompt: "Test", runtime: "external")
    @chat = room("Deadlock")
    @elsewhere = room("Elsewhere")
    @message = @chat.messages.create!(role: "user", user: @user, content: "Over to you")
  end

  teardown do
    @resume&.push(true)
    @threads&.each { |thread| thread.join(5) }
    Account.where(id: @account.id).update_all(disabled_at: nil)
    Agent.where(id: @resident.id).update_all(first_conversation_chat_id: nil, first_conversation_interaction_id: nil)
    chats = Chat.where(id: [ @chat, @elsewhere, @theirs, @occurrence&.chat ].compact.map(&:id)).to_a
    PendingWake.where(chat: chats).delete_all
    MessageHandoff.where(chat: chats).delete_all
    Commitment.where(source_chat: chats).delete_all
    AgentRuntimeInteraction.where(chat: chats).update_all(message_dispatch_id: nil)
    MessageDispatch.where(chat: chats).delete_all
    Message.where(chat: chats).update_all(runtime_interaction_id: nil)
    AgentRuntimeInteraction.where(chat: chats).delete_all
    Message.where(chat: chats).delete_all
    chats.each(&:destroy!)
    @rhythm&.destroy!
    [ @resident, @sibling ].compact.each(&:destroy!)
  end

  # The two decisions that take these locks: a held wake's release, and the
  # claim of a run a handoff woke.
  %i[release claim].each do |decision|
    # 18 Dec 2026: a message holds its author's row (its foreign key), then
    # updates its own room a second time, which checks that room's account.
    test "a #{decision} does not deadlock with the resident posting in another room" do
      prepare(decision)
      first { post_pausing_before_room_update(@elsewhere) }

      then_decide { send(decision) }

      assert_decided(decision)
      assert_equal 1, @elsewhere.messages.where(agent: @resident).count
    end

    # 15 Dec 2026: a run's result locks the resident to record its hooks, then
    # updates the run a second time, which checks the run's room.
    test "a #{decision} does not deadlock with a run recording its result" do
      run = running_run
      prepare(decision)
      first { record_result_pausing_after_hooks(run) }

      then_decide { send(decision) }

      assert_equal "completed", run.reload.execution_state
      assert_match(/no stop hook/, run.hook_warning)
    end

    # 16 Dec 2026: a resident's restart updates its row twice in one
    # transaction, and the second update checks the account.
    test "a #{decision} does not deadlock with the resident's row being written twice" do
      prepare(decision)
      first do
        resident = Agent.find(@resident.id)
        resident.update!(paused: true)
        pause
        resident.update!(paused: false)
      end

      then_decide { send(decision) }

      assert_decided(decision)
      assert_not @resident.reload.paused?
    end

    # Not seen in production: a commitment points at the room and the
    # resident, and its announcement then updates the room.
    test "a #{decision} does not deadlock with the resident committing in the room" do
      prepare(decision)
      first { commit_pausing_before_announcement(@resident) }

      then_decide { send(decision) }

      assert_decided(decision)
      assert Commitment.exists?(source_chat: @chat)
    end
  end

  # Asking for a resident who is just finishing here holds a wake for them,
  # and that row points at the resident. Every way to ask takes the room first.
  {
    "a tag" => -> { MessageHandoff.find(@handoff.id).dispatch! },
    "a knock" => -> { Chat.find(@chat.id).request_agent_response!(Agent.find(@resident.id), requested_by: "Reviewer", requester_agent: Agent.find(@sibling.id)) },
    "ask all" => -> { Chat.find(@chat.id).request_all_agents_response!(requested_by: "Reviewer", requester_agent: Agent.find(@sibling.id), except_agent_ids: [ @sibling.id ]) },
    "a post while they are busy" => -> { Chat.find(@chat.id).queue_wakes_for_busy!([ Agent.find(@resident.id) ], requested_by: "a message", message: Message.find(@message.id)) },
    "a due commitment" => -> { Commitment.find(@commitment.id).send(:wake!) }
  }.each do |name, ask|
    test "#{name} for a resident whose run is recording its result does not deadlock" do
      run = running_run
      prepare(:claim)
      @commitment = Commitment.create!(agent: @resident, source_chat: @chat, text: "Look again", due_at: 1.hour.from_now)
      @commitment.update_columns(status: "activated", activation_chat_id: @chat.id)
      first { record_result_pausing_after_hooks(run) }

      AgentRuntimeInteraction.stub(:live_activity_enabled?, true) { then_decide { instance_exec(&ask) } }

      assert_equal "completed", run.reload.execution_state
      assert PendingWake.open.exists?(chat: @chat, agent: @resident), "the request was lost"
    end
  end

  # The tagging post itself writes that row, in the transaction that saves it.
  test "a post that tags a resident whose run is recording its result does not deadlock" do
    run = running_run
    first { record_result_pausing_after_hooks(run) }

    post = then_decide do
      Chat.find(@chat.id).messages.create!(role: "assistant", agent: Agent.find(@sibling.id),
        content: "Your turn", handoff_recipient_ids: [ @resident.id ])
    end

    assert_equal "completed", run.reload.execution_state
    assert_equal [ @resident.id ], MessageHandoff.where(message: post).pluck(:recipient_agent_id)
  end

  # Releasing a wake reserves a run, which locks the room and the resident
  # again. Asking for a stronger lock the second time would wait for a row
  # that already points at the room, whose writer may be waiting for us.
  test "a wake's release does not deadlock with a commitment being written in the room" do
    prepare(:release)
    first { commit_pausing_before_announcement(@sibling) }

    # Every row is locked by the time the restart check runs; the reservation
    # comes straight after it.
    locked = lambda do |_agent|
      @resume.push(true)
      wait_until("the commitment's message to wait for the release") { blocked?(@first_pid, backend_pid) }
      false
    end
    Agents::RemoteRuntime.stub(:settling?, locked) { then_decide(resume: false) { release } }

    assert_decided(:release)
    assert Commitment.exists?(source_chat: @chat)
  end

  # What the locks are for: a withdrawal in flight is still waited for.
  test "archiving the room while a wake is released is waited for, and drops the wake" do
    prepare(:release)
    first { Chat.find(@chat.id).archive!; pause }

    then_decide(must_wait: true) { release }

    assert_equal "not_respondable", @wake.reload.drop_reason
  end

  test "disabling the account while a wake is released is waited for, and drops the wake" do
    prepare(:release)
    first { Account.where(id: @account.id).update_all(disabled_at: Time.current); pause }

    then_decide(must_wait: true) { release }

    assert_equal "not_respondable", @wake.reload.drop_reason
  end

  # Any other deadlock: the claim rolled back whole, so it is made again, once.
  # The greeting's room is deleted if the person spoke first elsewhere, so a
  # message being posted in it has to be waited for from the start.
  # So does the conversation a person is just starting.
  {
    "reserving" => -> { Agents::FirstConversation.new(Agent.find(@resident.id)).wake! },
    "claiming" => -> { Agents::FirstConversation.new(Agent.find(@resident.id)).claim(@run) { flunk "the greeting started" } }
  }.each do |step, greet|
    test "#{step} a greeting waits for a person posting in its room, and keeps the room" do
      owe_greeting(step)
      first { person_posts_pausing_after_insert(@elsewhere) }

      then_decide(must_wait: true) { instance_exec(&greet) }

      assert Message.exists?(chat: @elsewhere, user: @user, content: "Meanwhile"), "the person's message was lost"
      assert_equal "skipped", @resident.reload.first_conversation_greeting
    end

    test "#{step} a greeting waits for a person starting their own conversation" do
      @message.destroy!
      owe_greeting(step)
      first do
        @theirs = room("Theirs")
        @theirs.messages.create!(role: "user", user: @user, content: "Hello")
        pause
      end

      then_decide(must_wait: true) { instance_exec(&greet) }

      assert_equal [ "skipped", @theirs.id ], @resident.reload.values_at(:first_conversation_greeting, :first_conversation_chat_id)
    end
  end

  # A commitment flags a rhythm's run, so nobody is asked to tidy it away.
  test "reserving a rhythm tidy waits for a commitment being written in the room" do
    finished_rhythm_run
    first { commit_and_pause(@occurrence.chat) }

    then_decide(must_wait: true) { RhythmTidyCheckJob.perform_now(@occurrence.id) }

    assert @occurrence.reload.tidy_asked_at
    assert_nil @occurrence.tidy_interaction
  end

  test "claiming a rhythm tidy waits for a commitment being written in the room" do
    finished_rhythm_run
    RhythmTidyCheckJob.perform_now(@occurrence.id)
    wake = @occurrence.reload.tidy_interaction
    first { commit_and_pause(@occurrence.chat) }

    then_decide(must_wait: true) { AgentRuntimeInteraction.find(wake.id).claim_dispatch! }

    assert_equal "cancelled", wake.reload.execution_state
  end

  test "a claim killed by a deadlock is made again" do
    run = AgentRuntimeInteraction.reserve!(agent: @resident, chat: @chat)
    killed_claims(run, 1)

    assert_equal true, run.claim_dispatch!
    assert run.reload.dispatch_claimed_at
  end

  test "a claim killed twice gives up" do
    run = AgentRuntimeInteraction.reserve!(agent: @resident, chat: @chat)
    killed_claims(run, 2)

    assert_raises(ActiveRecord::Deadlocked) { run.claim_dispatch! }
    assert_nil run.reload.dispatch_claimed_at
  end

  test "a release killed by a deadlock is tried again" do
    prepare(:release)
    killed = ->(**) { raise ActiveRecord::Deadlocked, "deadlock detected" }

    PendingWake.stub(:release!, killed) do
      assert_enqueued_with(job: PendingWakeJob, args: [ @chat.id, @resident.id ]) do
        PendingWakeJob.perform_now(@chat.id, @resident.id)
      end
    end
  end

  # With live activity off the run is a bare job, and the queue is another
  # database. A transaction killed after asking must take the job with it, or
  # the retry asks twice (Mira, #1434).
  test "a knock killed after it asked leaves no job behind, and its retry asks once" do
    prepare(:claim)
    handoff = MessageHandoff.find(@handoff.id)
    kills = 1
    handoff.define_singleton_method(:update!) do |*args, **attributes|
      raise ActiveRecord::Deadlocked, "deadlock detected" if (kills -= 1) >= 0

      super(*args, **attributes)
    end

    AgentRuntimeInteraction.stub(:live_activity_enabled?, false) do
      assert_no_enqueued_jobs(only: ManualAgentResponseJob) do
        assert_raises(ActiveRecord::Deadlocked) { handoff.dispatch! }
      end
      assert_enqueued_jobs(1, only: ManualAgentResponseJob) { handoff.dispatch! }
    end
    assert_equal "triggered", handoff.reload.status
  end

  test "a handoff's knock killed by a deadlock is tried again" do
    prepare(:claim)
    @handoff.define_singleton_method(:dispatch!) { raise ActiveRecord::Deadlocked, "deadlock detected" }

    assert_enqueued_with(job: MessageHandoffJob, args: [ @handoff ]) { MessageHandoffJob.perform_now(@handoff) }
  end

  private

  # The claim does its work, then its transaction is rolled back.
  def killed_claims(run, times)
    run.define_singleton_method(:claim_dispatch_unchecked!) do
      next super() if times.zero?

      times -= 1
      transaction(requires_new: true) do
        super()
        raise ActiveRecord::Deadlocked, "deadlock detected"
      end
    end
  end

  def room(title)
    chat = @account.chats.new(model_id: "openrouter/auto", title: title, manual_responses: true)
    chat.agent_ids = [ @resident.id, @sibling.id ]
    chat.save!
    chat
  end

  def prepare(decision)
    if decision == :release
      @wake = PendingWake.queue!(chat: @chat, agent: @resident, requested_by: "a message", message: @message)
    else
      post = @chat.messages.create!(role: "assistant", agent: @sibling, content: "Your turn, please")
      @handoff = MessageHandoff.create!(message: post, chat: @chat, requester_agent: @sibling,
        recipient_agent: @resident, source: "tag")
    end
  end

  # The decision went ahead as it would have with nothing else going on.
  def assert_decided(decision)
    if decision == :release
      assert @wake.reload.released_at, "the wake was not released"
    else
      assert_nil @refusal
    end
  end

  def claim
    MessageHandoff.transaction { @refusal = MessageHandoff.find(@handoff.id).claim_refusal_reason }
  end

  def release
    AgentRuntimeInteraction.stub(:live_activity_enabled?, true) do
      PendingWake.release!(chat: Chat.find(@chat.id), agent: Agent.find(@resident.id))
    end
  end

  def post_pausing_before_room_update(chat)
    message = Chat.find(chat.id).messages.new(role: "assistant", agent: Agent.find(@resident.id), content: "Meanwhile")
    pause = method(:pause)
    message.define_singleton_method(:record_chat_message_time) { pause.call; super() }
    message.save!
  end

  # A post's first two statements: its own row, then the room's. Between them
  # only its foreign key holds the room.
  def person_posts_pausing_after_insert(chat)
    Message.insert!({ chat_id: chat.id, user_id: @user.id, role: "user", content: "Meanwhile" })
    pause
    Chat.find(chat.id).touch
  end

  def running_run
    @resident.update!(hook_expectations: { "stop" => { "state" => "expected", "source" => "owner" } })
    AgentRuntimeInteraction.reserve!(agent: @resident, chat: @chat).tap do |run|
      run.update!(execution_state: "running", dispatch_claimed_at: Time.current)
    end
  end

  def record_result_pausing_after_hooks(run)
    finishing = AgentRuntimeInteraction.find(run.id)
    pause = method(:pause)
    finishing.define_singleton_method(:update_column) { |*args| pause.call; super(*args) }
    finishing.with_lock { finishing.record_result!(status: 200, body: finished_body) }
  end

  # @resident's greeting in @elsewhere: still owed, or reserved as @run.
  def owe_greeting(step)
    greeting = { first_conversation_chat: @elsewhere, first_conversation_greeting: "owed", birth_committed_at: Time.current }
    if step == "claiming"
      @run = AgentRuntimeInteraction.reserve!(agent: @resident, chat: @elsewhere)
      greeting.merge!(first_conversation_greeting: "sent", first_conversation_interaction: @run)
    end
    @resident.update!(greeting)
  end

  # A scheduled rhythm run whose opening round has just ended.
  def finished_rhythm_run
    [ @resident, @sibling ].each do |agent|
      agent.update!(uuid: SecureRandom.uuid_v7, endpoint_url: "https://agent.example.com",
        trigger_bearer_token: "tr_valid", health_state: "healthy")
    end
    @rhythm = Rhythm.create!(account: @account, creator: @user, title: "Field notes", opening: "What came in?",
      cadence: "daily", time_of_day: "09:00", timezone: "UTC", agents: [ @resident, @sibling ])
    @occurrence = @rhythm.fire!(manual: true, request_key: "tidy").occurrence
    @occurrence.update_columns(manual: false, request_key: nil)
    MessageDispatchJob.perform_now(@occurrence.message_dispatch)
    @occurrence.message_dispatch.runtime_interactions.each do |run|
      run.update_columns(dispatch_claimed_at: 1.minute.ago)
      run.finish_execution!("completed")
    end
  end

  def commit_and_pause(chat)
    Commitment.create!(agent: Agent.find(@resident.id), source_chat: Chat.find(chat.id), text: "Look again", due_at: 1.hour.from_now)
    pause
  end

  def commit_pausing_before_announcement(resident)
    chat, resident = Chat.find(@chat.id), Agent.find(resident.id)
    Commitment.create!(agent: resident, source_chat: chat, text: "Look again", due_at: 1.hour.from_now)
    pause
    chat.messages.create!(role: "assistant", agent: resident, content: "I'll look again")
  end

  def finished_body
    hooks = [ { "id" => "wake", "event" => "session_start", "enabled" => true, "approved" => true } ]
    { "status" => "ok", "returncode" => 0, "telemetry" => { "hooks" => { "status" => "ok", "hooks" => hooks } } }
  end

  # The other half: its own connection and transaction, stopped at `pause`
  # with its first locks held.
  def first(&block)
    @paused = Queue.new
    @resume = Queue.new
    @first_result = Queue.new
    in_thread do
      @first_pid = backend_pid
      ActiveRecord::Base.transaction(&block)
      @first_result << :committed
    rescue StandardError => error
      @paused << error
      @first_result << error
    end
    reached = @paused.pop(timeout: 10)
    raise reached if reached.is_a?(Exception)

    assert_equal :paused, reached, "the other transaction never paused"
  end

  def pause
    @paused << :paused
    @resume.pop
  end

  # The decision runs until it waits for the other half or is done; then the
  # other half goes on. Neither may be the one Postgres kills.
  def then_decide(resume: true, must_wait: false, &decision)
    pid = Queue.new
    result = Queue.new
    decider = in_thread do
      pid << backend_pid
      result << decision.call
    rescue StandardError => error
      result << error
    end
    if resume
      waiter = pid.pop(timeout: 10)
      waited = false
      wait_until("the decision to wait or finish") { (waited = blocked?(waiter, @first_pid)) || !decider.alive? }
      assert waited, "the decision did not wait for the write in flight" if must_wait
      @resume.push(true)
    end
    outcomes = [ @first_result.pop(timeout: 10), result.pop(timeout: 10) ]
    outcomes.grep(Exception).each { |error| raise error }
    assert_equal :committed, outcomes.first, "the other transaction never finished"
    outcomes.last
  end

  def in_thread(&block)
    thread = Thread.new { ActiveRecord::Base.connection_pool.with_connection(&block) }
    (@threads ||= []) << thread
    thread
  end

  def wait_until(what, timeout: 5)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    until yield
      flunk "timed out waiting for #{what}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      sleep 0.02
    end
  end

  def blocked?(waiter, holder)
    ActiveRecord::Base.uncached do
      ActiveRecord::Base.connection.select_value("SELECT #{Integer(holder)} = ANY(pg_blocking_pids(#{Integer(waiter)}))")
    end
  end

  def backend_pid = ActiveRecord::Base.uncached { ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()") }

end
