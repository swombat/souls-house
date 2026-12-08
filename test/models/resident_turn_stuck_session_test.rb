require "test_helper"
require "webmock/minitest"

# #1263: a turn left unknown (Chris, 5 Dec 2026) held its session for 44
# hours while every later turn was refused as a neutral "busy" and nobody
# was told. An unknown holder now refuses as a failure that nothing retries,
# and its entry into unknown tells the site admins once.
class ResidentTurnStuckSessionTest < ActiveSupport::TestCase

  include ActiveJob::TestHelper
  include ActionMailer::TestHelper

  setup do
    @agent = agents(:research_assistant)
    @agent.update!(trigger_bearer_token: "synthetic")
    @admin = users(:site_admin_user)
    @previous_async = ENV["SOULSHOUSE_ASYNC_TURNS"]
    ENV["SOULSHOUSE_ASYNC_TURNS"] = "1"
  end

  teardown do
    ENV["SOULSHOUSE_ASYNC_TURNS"] = @previous_async
  end

  def interaction(session, trigger_kind: "wake")
    AgentRuntimeInteraction.create!(
      agent: @agent, trigger_kind: trigger_kind, session_id: session,
      started_at: Time.current, endpoint_url: "https://runtime.example.test"
    )
  end

  def holder(session, state)
    turn = ResidentTurn.enqueue!(interaction(session), { session_id: session, request: "prompt" })
    turn.update!(state: state, admitted_at: 1.hour.ago)
    turn
  end

  def trigger(run, session)
    ChaosTriggerClient.new("https://runtime.example.test", "synthetic").request_response(
      conversation_id: nil, requested_by: "souls.house", session_id: session, request: "wake",
      trigger_kind: "wake", interaction: run
    )
  end

  test "an unknown holder refuses as stuck; a running one stays plain busy" do
    holder("stuck-session", "unknown")
    holder("busy-session", "running")

    error = assert_raises(ResidentTurn::SessionStuck) do
      ResidentTurn.enqueue!(interaction("stuck-session"), { session_id: "stuck-session", request: "x" })
    end
    assert_equal "unknown", error.turn.state

    error = assert_raises(ResidentTurn::SessionBusy) do
      ResidentTurn.enqueue!(interaction("busy-session"), { session_id: "busy-session", request: "x" })
    end
    refute_kind_of ResidentTurn::SessionStuck, error
  end

  test "a turn refused by a stuck session is a failure with its own category, not neutral busy" do
    holder("stuck-session", "unknown")
    run = interaction("stuck-session")
    result = trigger(run, "stuck-session")

    assert_equal 423, result[:status]
    assert_equal ChaosTriggerClient::SESSION_STUCK, result.dig(:body, "error_kind")
    run.record_result!(result)
    run.reload
    assert_equal :failure, run.streak_outcome
    assert_equal "session_stuck", run.failure_category
    assert_includes RunFailureNotice.cause_for("session_stuck"), "site admin"
  end

  test "a turn behind an ordinary running turn stays neutral busy" do
    holder("busy-session", "running")
    run = interaction("busy-session")
    result = trigger(run, "busy-session")

    assert_equal 409, result[:status]
    assert_equal "already_running", result.dig(:body, "status")
    run.record_result!(result)
    assert_equal :neutral, run.reload.streak_outcome
  end

  test "a person's run refused by a stuck session fails and is not handed back to the busy retry" do
    holder("stuck-room", "unknown")
    chat = @agent.account.chats.new(title: "Stuck room", manual_responses: true)
    chat.agents = [ @agent ]
    chat.save!
    run = interaction("stuck-room", trigger_kind: "conversation")
    run.update!(run_id: SecureRandom.uuid, chat: chat, execution_state: "queued", wake_source_kinds: [ "human" ])
    run.record_result!(trigger(run, "stuck-room"))

    assert_equal "failed", run.reload.execution_state
    refute BusyRunRetryJob.retry?(run)
  end

  test "entering unknown alerts once, however often the poll records it" do
    turn = holder("alert-session", "running")

    assert_enqueued_jobs 1, only: StuckResidentTurnAlertJob do
      turn.record_check!(state: "unknown", diagnostic: "Runtime cannot confirm process exit")
      turn.record_check!(state: "unknown", diagnostic: "Runtime cannot confirm process exit")
      turn.record_check!(diagnostic: "Runtime check failed (Net::ReadTimeout)")
    end
    assert turn.reload.unknown_since

    assert_no_enqueued_jobs only: StuckResidentTurnAlertJob do
      holder("other-session", "starting").record_check!(state: "running")
    end
  end

  test "an alert whose job was never queued is queued again by a later poll, and stops once sent" do
    turn = holder("lost-enqueue", "running")
    StuckResidentTurnAlertJob.stub(:perform_later, ->(*) { raise "queue database unavailable" }) do
      assert_raises(RuntimeError) { turn.record_check!(state: "unknown", diagnostic: "Runtime cannot confirm process exit") }
    end
    assert turn.reload.unknown_since, "the latch committed before the enqueue failed"
    assert turn.completion_context["unknown_alert_pending"]

    assert_nil turn.completion_context["unknown_alert_queued_at"], "a failed enqueue isn't counted"

    # The very next poll, not 30 minutes later.
    assert_enqueued_jobs(1, only: StuckResidentTurnAlertJob) { turn.record_check!(diagnostic: "still unknown") }
    assert_no_enqueued_jobs(only: StuckResidentTurnAlertJob) { turn.record_check!(state: "unknown") }
    assert_emails(StuckResidentTurnAlertJob.recipients.size) { StuckResidentTurnAlertJob.perform_now(turn.id) }
    refute turn.reload.completion_context["unknown_alert_pending"]

    travel 2 * ResidentTurn::UNKNOWN_ALERT_RETRY_AFTER do
      assert_no_enqueued_jobs(only: StuckResidentTurnAlertJob) { turn.record_check!(state: "unknown") }
      assert_no_emails { StuckResidentTurnAlertJob.perform_now(turn.id) }
    end
  end

  test "a send that keeps failing is retried a bounded number of times" do
    turn = holder("failing-send", "running")
    queued = 0
    ResidentHealthMailer.stub(:turn_outcome_unknown, ->(*) { raise Net::SMTPServerBusy, "busy" }) do
      StuckResidentTurnAlertJob.stub(:perform_later, ->(*) { queued += 1 }) do
        12.times do |pass|
          travel(pass * (ResidentTurn::UNKNOWN_ALERT_RETRY_AFTER + 1.minute)) do
            turn.record_check!(state: "unknown")
            StuckResidentTurnAlertJob.perform_now(turn.id)
          end
        end
      end
    end
    assert_equal ResidentTurn::UNKNOWN_ALERT_MAX_ATTEMPTS, queued
    assert turn.reload.completion_context["unknown_alert_pending"], "still owed; the banner keeps showing it"
  end

  test "the alert emails each site admin once and stops once the turn is no longer unknown" do
    turn = holder("alert-session", "running")
    turn.record_check!(state: "unknown", diagnostic: "Runtime cannot confirm process exit")
    admins = StuckResidentTurnAlertJob.recipients
    assert_includes admins, @admin

    # Deliveries aren't cleared between tests here (ActionMailer::TestHelper
    # alone doesn't), so read only the ones this job made: an earlier test's
    # alert to the same admin names another dispatch (CI, #1282).
    sent_before = ActionMailer::Base.deliveries.size
    assert_emails admins.size do
      StuckResidentTurnAlertJob.perform_now(turn.id)
    end
    mail = ActionMailer::Base.deliveries.drop(sent_before).find { |delivery| delivery.to == [ @admin.email_address ] }
    assert_match "stuck", mail.subject
    assert_match turn.dispatch_id, mail.text_part.body.to_s

    assert_no_emails { StuckResidentTurnAlertJob.perform_now(turn.id) }

    resolved = holder("resolved-session", "running")
    resolved.record_check!(state: "unknown")
    resolved.update!(state: "cancelled", finished_at: Time.current)
    assert_no_emails { StuckResidentTurnAlertJob.perform_now(resolved.id) }
  end

  test "only a site admin receives the stuck-turn email" do
    turn = holder("alert-session", "unknown")
    outsider = users(:existing_user)
    refute outsider.site_admin

    assert_nil ResidentHealthMailer.turn_outcome_unknown(turn, outsider).message.to
  end

  test "Site Admin's banner lists unknown turns and is absent when there are none" do
    assert_nil ResidentTurn.stuck_payload

    holder("busy-session", "running")
    assert_nil ResidentTurn.stuck_payload

    turn = holder("stuck-session", "running")
    turn.record_check!(state: "unknown")
    payload = ResidentTurn.stuck_payload
    assert_equal 1, payload[:count]
    assert_equal @agent.name, payload[:turns].first[:resident]
    assert_equal turn.reload.unknown_since.iso8601, payload[:turns].first[:since]
  end

end
