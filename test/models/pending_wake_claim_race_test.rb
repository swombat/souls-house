require "test_helper"

# A held wake's release and claim against a withdrawal in flight (Mira's
# second review of #252), on two real connections. Non-transactional, so the
# row locks are actually contended: the withdrawal is paused inside its own
# transaction, after its write, until Postgres reports the release or claim
# blocked on it. The decision must then see the committed withdrawal.
# Without the locks the decision doesn't wait, reads the old row, and lets
# the run start.
class PendingWakeClaimRaceTest < ActiveSupport::TestCase

  self.use_transactional_tests = false

  setup do
    @user = users(:existing_user)
    @account = accounts(:existing_user_account)
    @resident = @account.agents.create!(name: "Busy", system_prompt: "Test", runtime: "external")
    @sibling = @account.agents.create!(name: "Reviewer", system_prompt: "Test", runtime: "external")
    @chat = @account.chats.new(model_id: "openrouter/auto", title: "Race", manual_responses: true)
    @chat.agent_ids = [ @resident.id, @sibling.id ]
    @chat.save!
    @message = @chat.messages.create!(role: "user", user: @user, content: "Over to you")
  end

  teardown do
    @release&.push(true)
    @threads&.each { |thread| thread.join(5) }
    next unless @chat

    PendingWake.where(chat: @chat).delete_all
    AgentRuntimeInteraction.where(chat: @chat).update_all(message_dispatch_id: nil)
    MessageDispatch.where(chat: @chat).delete_all
    MessageHandoff.where(chat: @chat).delete_all
    AgentRuntimeInteraction.where(chat: @chat).delete_all
    Message.where(chat: @chat).delete_all
    @chat.destroy!
    [ @resident, @sibling ].each(&:destroy!)
  end

  test "a discard in flight when the released run claims is waited for, and stops the run" do
    run = released_run
    withdrawing { Message.find(@message.id).discard! }

    claimed = decide { AgentRuntimeInteraction.find(run.id).claim_dispatch! }

    assert_equal false, claimed
    assert_equal "cancelled", run.reload.execution_state
    assert_equal "claim_refused:sources_withdrawn", run.released_pending_wake.drop_reason
  end

  test "a pause in flight when the released run claims is waited for, and stops the run" do
    run = released_run
    withdrawing { Agent.find(@resident.id).update!(paused: true) }

    claimed = decide { AgentRuntimeInteraction.find(run.id).claim_dispatch! }

    assert_equal false, claimed
    assert_equal "claim_refused:paused", run.released_pending_wake.reload.drop_reason
  end

  test "an edit in flight when the wake is released is waited for, and withdraws its message" do
    wake = PendingWake.queue!(chat: @chat, agent: @resident, requested_by: "a message", message: @message)
    withdrawing { Message.find(@message.id).update_as_author(content: "Never mind") }

    decide do
      AgentRuntimeInteraction.stub(:live_activity_enabled?, true) do
        PendingWake.release!(chat: Chat.find(@chat.id), agent: Agent.find(@resident.id))
      end
    end

    assert_equal "sources_withdrawn", wake.reload.drop_reason
    assert_equal 0, AgentRuntimeInteraction.where(chat: @chat).count
  end

  # Mira's third review: the busy trigger's transaction has written its wake
  # but not committed when the busy run ends. The run-end release can't see
  # the wake and finds nothing to do; the wake's own after-commit release
  # must then pick it up.
  test "a wake committed after the run-end release looked is still released" do
    busy = AgentRuntimeInteraction.reserve!(agent: @resident, chat: @chat)
    @chat.messages.create!(role: "assistant", agent: @sibling, content: "Review posted mid-run")
    @release = Queue.new
    queued = Queue.new
    AgentRuntimeInteraction.stub(:live_activity_enabled?, true) do
      in_thread do
        ActiveRecord::Base.transaction do
          outcome = Chat.find(@chat.id).request_agent_response!(Agent.find(@resident.id),
            requested_by: "Reviewer", requester_agent: Agent.find(@sibling.id))
          queued << outcome
          @release.pop
        end
      rescue StandardError => error
        queued << error
      end
      assert_equal :queued, queued.pop(timeout: 10)

      # The run ends, and its release job runs now, while the wake is still
      # uncommitted: it can't see the wake and does nothing.
      assert_enqueued_with(job: PendingWakeJob) { busy.finish_execution!("completed") }
      perform_enqueued_jobs(only: PendingWakeJob)
      assert_nil PendingWake.where(chat: @chat).pick(:released_at)

      @release.push(true)
      @threads.each { |thread| thread.join(10) }
      perform_enqueued_jobs(only: PendingWakeJob)
    end

    wake = PendingWake.find_by!(chat: @chat, agent: @resident)
    assert wake.released_at, "the wake's own after-commit release should have run"
    assert_equal "queued", wake.released_interaction.execution_state
  end

  # One post tags two residents: the free one's run claims while the busy
  # one's request is being held. The claim locks the message and then the
  # chat; holding the request has the chat and then points a row at the same
  # message. In production Postgres broke that deadlock by killing one side,
  # and the tag was lost (22 Dec 2026, erAyxY).
  test "a claim does not deadlock with a wake being held for the same message" do
    run = released_run

    assert_equal true, holding_a_wake_during { AgentRuntimeInteraction.find(run.id).claim_dispatch! }
    assert run.reload.dispatch_claimed_at
  end

  test "a handoff's claim does not deadlock with a wake being held for the same message" do
    post = @chat.messages.create!(role: "assistant", agent: @sibling, content: "Over to you both")
    handoff = MessageHandoff.create!(message: post, chat: @chat, requester_agent: @sibling,
      recipient_agent: @resident, source: "tag")
    @message = post

    refusal = holding_a_wake_during do
      MessageHandoff.transaction { MessageHandoff.find(handoff.id).claim_refusal_reason }
    end
    assert_nil refusal
  end

  private

  # Hold the chat as MessageHandoff#dispatch! does, run the claim until it
  # blocks on the chat (it has the message by then), and only then queue the
  # other resident's wake for that message. Returns the claim's result.
  def holding_a_wake_during(&claim)
    withdrawing do
      chat = Chat.find(@chat.id)
      chat.lock!
      @after_block = -> { PendingWake.queue!(chat: chat, agent: Agent.find(@sibling.id), requested_by: "a tag", message: Message.find(@message.id)) }
    end
    result = decide(&claim)
    @threads.each { |thread| thread.join(5) }
    assert PendingWake.open.exists?(chat: @chat, agent: @sibling), "the other resident's request was lost"
    result
  end

  # A wake released into a reserved, unclaimed run.
  def released_run
    PendingWake.queue!(chat: @chat, agent: @resident, requested_by: "a message", message: @message)
    AgentRuntimeInteraction.stub(:live_activity_enabled?, true) do
      PendingWake.release!(chat: @chat, agent: @resident)
    end
    PendingWake.find_by!(chat: @chat, agent: @resident).released_interaction.tap { |run| assert run }
  end

  # Start the withdrawal on its own connection and hold its transaction open
  # after the write, until the decision has blocked on it.
  def withdrawing(&write)
    @release = Queue.new
    written = Queue.new
    in_thread do
      ActiveRecord::Base.transaction do
        write.call
        written << backend_pid
        @release.pop
        @after_block&.call
      end
    rescue StandardError => error
      written << error
    end
    result = written.pop(timeout: 10)
    raise result if result.is_a?(Exception)

    assert_kind_of Integer, result, "the withdrawal never wrote"
    @holder = result
  end

  # Run the decision on another connection; it must block on the withdrawal.
  # Then let the withdrawal commit and return the decision's result.
  def decide(&decision)
    results = Queue.new
    started = Queue.new
    in_thread do
      started << backend_pid
      results << decision.call
    rescue StandardError => error
      results << error
    end
    wait_for_blocked(started.pop(timeout: 10), @holder)
    @release.push(true)
    result = results.pop(timeout: 10)
    raise result if result.is_a?(Exception)

    result
  end

  def in_thread(&block)
    thread = Thread.new { ActiveRecord::Base.connection_pool.with_connection(&block) }
    (@threads ||= []) << thread
    thread
  end

  # Named by backend, not counted: parallel test workers share one Postgres,
  # and another worker's lock wait must not open this barrier.
  def wait_for_blocked(waiter, holder, timeout: 5)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    until blocked?(waiter, holder)
      flunk "expected the decision to block on the withdrawal" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      sleep 0.02
    end
  end

  def blocked?(waiter, holder)
    ActiveRecord::Base.uncached do
      ActiveRecord::Base.connection.select_value("SELECT #{Integer(holder)} = ANY(pg_blocking_pids(#{Integer(waiter)}))")
    end
  end

  def backend_pid = ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")

end
