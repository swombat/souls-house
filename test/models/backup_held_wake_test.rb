require "test_helper"

# A backup holds a resident for a minute or two. Whatever asks for them in that
# time is kept and wakes them once when the backup lets go (#1466): before, the
# message was accepted and its wake dropped without a word.
class BackupHeldWakeTest < ActiveSupport::TestCase

  include ActiveJob::TestHelper

  setup do
    @user = users(:user_1)
    @held = agents(:research_assistant)
    @free = agents(:code_reviewer)
    @held.account.update!(use_system_ai_credentials: false, openrouter_api_key: "test-only-router")
    @held.update!(restic_password: "synthetic-restic-password", uuid: SecureRandom.uuid)
    @placement = AgentPlacement.create!(agent: @held, backend: "hetzner_cloud", state: "ready", provider_server_id: 4242)
    enrollment, token = RunnerEnrollment.mint!(placement: @placement)
    enrollment.confirm_provider_server!(4242)
    enrollment.enroll!(token:, public_key: Base64.strict_encode64("k" * 32), reported_server_id: 4242, facts: {}, nonce: SecureRandom.hex(16))
    enrollment.heartbeat!(reported_server_id: 4242, facts: {}, nonce: SecureRandom.hex(16))
    @alone = @held.account.chats.create!(title: "Just us", manual_responses: true, agents: [ @held ])
    @room = @held.account.chats.create!(title: "Both", manual_responses: true, agents: [ @held, @free ])
  end

  test "a message to a resident being backed up waits, then wakes them once when the backup lets go" do
    begin_backup
    message = post(@alone, "Are you there?")

    assert_nil message.message_dispatch
    wake = PendingWake.open.find_by!(chat: @alone, agent: @held)
    assert_equal message, wake.sources.sole.message

    # Its own after-commit release finds the backup still holding: not yet.
    PendingWakeJob.perform_now(@alone.id, @held.id)
    assert_nil wake.reload.released_at
    assert_nil wake.dropped_at
    assert_empty runs(@alone)

    assert_enqueued_with(job: PendingWakeJob, args: [ @alone.id, @held.id ]) { end_backup }
    2.times { PendingWakeJob.perform_now(@alone.id, @held.id) }
    assert_equal [ wake.reload.released_interaction ], runs(@alone).to_a
    assert_match(/being backed up/, wake.prompt_note)
    assert wake.released_interaction.claim_dispatch!
  end

  test "a failed backup that lets go releases the request too" do
    begin_backup
    post(@alone, "Are you there?")
    assert_enqueued_with(job: PendingWakeJob, args: [ @alone.id, @held.id ]) { end_backup(state: "failed") }
  end

  test "settling a backup without releasing its hold wakes no one" do
    begin_backup
    post(@alone, "Are you there?")
    clear_enqueued_jobs
    assert_no_enqueued_jobs(only: PendingWakeJob) do
      VmBackup.holding.sole.update!(state: "failed", failure_reason: "Backup deadline expired; hold retained")
    end
  end

  test "a mention holds the resident being backed up and wakes the other now" do
    begin_backup
    message = post(@room, "@Research Assistant and @Code Reviewer, thoughts?")

    assert_equal [ @free.id ], message.message_dispatch.target_agent_ids
    assert PendingWake.open.exists?(chat: @room, agent: @held)
    receipts = Messages::HumanMentionReceipts.new(message, sole_resident: false).call
    assert_equal({ @held.to_param => "held", @free.to_param => "queued" }, receipts.to_h { |r| [ r[:recipient_id], r[:state] ] })
  end

  test "a backup that begins between acceptance and reservation holds the request instead of cancelling it" do
    message = post(@room, "@Research Assistant?")
    begin_backup
    MessageDispatchJob.perform_now(message.message_dispatch)

    assert_equal [ "cancelled", "held_for_backup" ], message.message_dispatch.reload.values_at(:status, :reason)
    wake = PendingWake.open.find_by!(chat: @room, agent: @held)
    assert_equal message, wake.sources.sole.message
    assert_equal "held", Messages::HumanMentionReceipts.new(message, sole_resident: false).call.sole[:state]

    end_backup
    PendingWakeJob.perform_now(@room.id, @held.id)
    assert_equal 1, runs(@room).count
  end

  test "a round reserves whoever is free and holds the one being backed up" do
    message = post(@room, "@Research Assistant and @Code Reviewer, thoughts?")
    begin_backup
    MessageDispatchJob.perform_now(message.message_dispatch)

    assert message.message_dispatch.reload.reserved?
    assert_equal [ @free ], @room.agent_runtime_interactions.map(&:agent)
    assert PendingWake.open.exists?(chat: @room, agent: @held)
  end

  test "an opening mention in a new conversation is held too" do
    begin_backup
    chat = @held.account.chats.create_with_message!({ title: "New", manual_responses: true },
      message_content: "@Research Assistant and @Code Reviewer, hello", user: @user, agent_ids: [ @held.id, @free.id ])

    assert_equal [ @free.id ], MessageDispatch.find_by!(chat: chat).target_agent_ids
    assert_equal chat.messages.sole, PendingWake.open.find_by!(chat: chat, agent: @held).sources.sole.message
  end

  test "a rhythm a resident opened for itself waits as the same dispatch, then runs with its invitation" do
    dispatch = rhythm_dispatch(creator_agent: @held, agents: [ @held ])
    begin_backup
    assert_enqueued_with(job: MessageDispatchJob, args: [ dispatch ]) { MessageDispatchJob.perform_now(dispatch) }
    assert dispatch.reload.pending?
    assert_empty PendingWake.all

    end_backup
    2.times { MessageDispatchJob.perform_now(dispatch) }
    run = dispatch.reload.runtime_interactions.sole
    assert_equal [ @held, [ "scheduled" ] ], [ run.agent, run.wake_source_kinds ]
    assert run.claim_dispatch!
    request = ExternalAgentResponseRequest.new(agent: @held, chat: dispatch.chat, interaction: run)
    assert_match(/RHYTHM INVITATION/, request.send(:rhythm_invitation_context))
  end

  test "a rhythm's round waits together, but not for a backup that never lets go" do
    dispatch = rhythm_dispatch(creator: @user, agents: [ @held, @free ])
    begin_backup
    MessageDispatchJob.perform_now(dispatch)
    assert_empty dispatch.reload.runtime_interactions

    travel MessageDispatch::BACKUP_WAIT + 1.second do
      MessageDispatchJob.perform_now(dispatch)
    end
    assert dispatch.reload.reserved?
    assert_equal [ @free ], dispatch.runtime_interactions.map(&:agent)
  end

  test "a backup that begins once part of a round is reserved puts the whole round back to waiting" do
    dispatch = rhythm_dispatch(creator: @user, agents: [ @held, @free ])
    dispatch.update_columns(target_agent_ids: [ @free.id, @held.id ])
    reserve = AgentRuntimeInteraction.method(:reserve!)
    order = []
    clear_enqueued_jobs
    AgentRuntimeInteraction.stub(:reserve!, ->(agent:, **options) {
      order << agent
      begin_backup if agent == @held
      reserve.call(agent: agent, **options)
    }) { dispatch.reserve! }

    assert_equal [ @free, @held ], order
    assert dispatch.pending?, "the row in hand is as the database has it"
    assert_nil dispatch.runtime_interaction_id
    assert dispatch.reload.pending?
    assert_empty AgentRuntimeInteraction.where(chat: dispatch.chat)
    assert_no_enqueued_jobs only: ManualAgentResponseJob
    assert_enqueued_with(job: MessageDispatchJob, args: [ dispatch ])

    # The stubbed issue ran inside the savepoint and went with it.
    begin_backup unless Backup::VmResident.held?(@held)
    end_backup
    assert_enqueued_jobs(2, only: ManualAgentResponseJob) { MessageDispatchJob.perform_now(dispatch) }
    assert_equal [ @free, @held ], dispatch.reload.runtime_interactions.order(:id).map(&:agent)
  end

  test "deleting the message while it waits withdraws it" do
    begin_backup
    message = post(@alone, "Never mind")
    message.discard!
    end_backup
    PendingWakeJob.perform_now(@alone.id, @held.id)

    assert_empty runs(@alone)
    assert_equal "sources_withdrawn", PendingWake.find_by!(chat: @alone, agent: @held).drop_reason
  end

  test "the ask buttons hold instead of refusing" do
    begin_backup
    assert_equal :queued, @room.request_agent_response!(@held, requested_by: "Daniel", user: @user)
    asked = @room.request_all_agents_response!(requested_by: "Daniel", user: @user)
    assert_equal({ triggered: [ @free ], queued: [ @held ] }, asked)
  end

  test "ask all holds a resident whose backup began after the ask" do
    begin_backup
    AllAgentsResponseJob.perform_now(@room, [ @held.id, @free.id ], wake_source_kinds: [ "human" ], requested_by_user: @user)

    assert_equal [ @free ], @room.agent_runtime_interactions.map(&:agent)
    assert_equal @user, PendingWake.open.find_by!(chat: @room, agent: @held).sources.sole.user
  end

  test "another resident's tag is held, and its receipt says so" do
    begin_backup
    message = @room.messages.create!(role: "assistant", agent: @free, content: "@Research Assistant ready", handoff_recipient_ids: [])
    handoff = message.handoffs.sole
    handoff.dispatch!
    assert_equal "held", handoff.reload.receipt_state
  end

  test "a native ask for one resident is refused with the reason, and leaves nothing behind" do
    begin_backup
    error = assert_raises(Agent::RuntimeAvailability::HeldForBackup) { invoke(@held) }
    assert_equal "backup_pending", error.code
    assert_match(/being backed up/, error.message)

    assert_raises(Agent::RuntimeAvailability::HeldForBackup) { invoke(nil, chat: @alone) }
    assert_empty PendingWake.all
    assert_empty MessageDispatch.where(kind: "invoke")
  end

  test "a native ask for everyone wakes the free one and holds the other for the person who asked" do
    begin_backup
    dispatch = invoke(nil)
    assert dispatch.reserved?
    assert_equal @user, PendingWake.open.find_by!(chat: @room, agent: @held).sources.sole.user
  end

  test "a hold that outlasts the backup's deadline is explained once to the person waiting" do
    begin_backup
    post(@alone, "Are you there?")
    post(@alone, "Hello?")
    wake = PendingWake.open.find_by!(chat: @alone, agent: @held)
    2.times do
      assert_enqueued_with(job: BackupHoldNoticeJob, args: [ wake.id ]) { PendingWakeJob.perform_now(@alone.id, @held.id) }
    end

    assert_difference -> { @alone.messages.where(role: "system").count }, 1 do
      2.times { BackupHoldNoticeJob.perform_now(wake.id) }
    end
    assert_match(/taking much longer than usual/, @alone.messages.where(role: "system").last.content)
  end

  test "a wake queued behind a busy run is explained too when a backup starts before its release" do
    run = AgentRuntimeInteraction.reserve!(agent: @held, chat: @alone)
    post(@alone, "And another thing")
    run.finish_execution!("completed")
    begin_backup
    wake = PendingWake.open.find_by!(chat: @alone, agent: @held)
    assert_enqueued_with(job: BackupHoldNoticeJob, args: [ wake.id ]) { PendingWakeJob.perform_now(@alone.id, @held.id) }
  end

  test "no notice once the backup has let go" do
    wake = waiting_message.first
    end_backup
    assert_no_notice(wake)
  end

  test "no notice for a resident's own request, or when the person's message was deleted beside one" do
    wake, message = waiting_message(@room)
    PendingWake.queue!(chat: @room, agent: @held, requested_by: @free.name, requester_agent: @free)
    message.discard!
    assert wake.reload.standing_source?
    assert_no_notice(wake)
  end

  test "no notice promising an answer from a paused resident or in an archived room" do
    wake = waiting_message.first
    @held.update!(paused: true)
    assert_no_notice(wake)
    @held.update!(paused: false)
    @alone.archive!
    assert_no_notice(wake)
  end

  private

  def waiting_message(chat = @alone)
    begin_backup
    message = post(chat, "@Research Assistant, are you there?")
    [ PendingWake.open.find_by!(chat: chat, agent: @held), message ]
  end

  def assert_no_notice(wake)
    assert_no_difference(-> { Message.where(role: "system").count }) { BackupHoldNoticeJob.perform_now(wake.id) }
  end

  def rhythm_dispatch(**attributes)
    Rhythm.create!(account: @held.account, title: "Round", opening: "Morning notes", cadence: "daily", time_of_day: "09:00",
      timezone: "UTC", **attributes).fire!(manual: true, request_key: SecureRandom.uuid).occurrence.message_dispatch
  end

  def begin_backup = Backup::VmResident.issue!(placement: @placement)

  def end_backup(state: "verified")
    VmBackup.holding.sole.update!(state: state, released_at: Time.current)
  end

  def post(chat, content)
    result = Messages::PostFromHuman.new(chat: chat, user: @user, content: content).call
    assert result.created?
    result.message
  end

  def invoke(agent, chat: @room)
    MessageDispatch.invoke!(chat: chat, user: @user, client_invocation_id: SecureRandom.uuid, agent: agent)
  end

  def runs(chat) = chat.agent_runtime_interactions.where(agent: @held)

end
