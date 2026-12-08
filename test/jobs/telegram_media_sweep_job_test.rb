require "test_helper"
require "webmock/minitest"

class TelegramMediaSweepJobTest < ActiveSupport::TestCase

  setup do
    @agent = agents(:research_assistant)
    @agent.update!(
      runtime: "external",
      endpoint_url: "https://agent.example.com",
      trigger_bearer_token: "tr_valid",
      telegram_bot_token: "123:ABC",
      telegram_bot_username: "media_bot"
    )
    @subscription = @agent.telegram_subscriptions.create!(
      user: users(:user_1),
      telegram_chat_id: 444
    )
  end

  test "fails pending media older than 15 minutes, notifies sender once, and wakes later addressed messages" do
    stuck = create_media_message("voice", age: 16.minutes)
    @subscription.telegram_messages.create!(
      role: "user",
      text: "Are you there?",
      sender_name: "Daniel",
      sent_at: 1.second.from_now
    )
    send_stub = stub_request(:post, "https://api.telegram.org/bot123:ABC/sendMessage")
      .to_return(status: 200, body: { ok: true, result: {} }.to_json)

    assert_enqueued_with(job: TelegramAgentTriggerJob, args: [ @subscription, stuck ]) do
      TelegramMediaSweepJob.perform_now
    end

    stuck.reload
    assert_equal "failed", stuck.media_status
    assert_equal "timed_out", stuck.media_error
    assert_equal "[Voice message could not be received]", stuck.text
    assert stuck.wake_enqueued_at.present?
    assert_requested send_stub, times: 1

    # Re-running the sweep is a no-op.
    assert_no_enqueued_jobs only: TelegramAgentTriggerJob do
      TelegramMediaSweepJob.perform_now
    end
    assert_requested send_stub, times: 1
  end

  test "leaves young pending media and already-settled media alone" do
    young = create_media_message("photo", age: 14.minutes)
    ready = create_media_message("photo", age: 2.hours, status: "ready")
    failed = create_media_message("photo", age: 2.hours, status: "failed", error: "too_large")
    send_stub = stub_request(:post, "https://api.telegram.org/bot123:ABC/sendMessage")

    assert_no_enqueued_jobs only: TelegramAgentTriggerJob do
      TelegramMediaSweepJob.perform_now
    end

    assert_equal "pending", young.reload.media_status
    assert_equal "ready", ready.reload.media_status
    assert_equal "failed", failed.reload.media_status
    assert_equal "too_large", failed.media_error
    assert_not_requested send_stub
  end

  test "unaddressed stuck group media fails silently and wakes a later addressed mention" do
    group = @agent.telegram_groups.create!(telegram_chat_id: -100_45, title: "MGL")
    group.allow!(by: users(:user_1))
    stuck = create_media_message("photo", subscription: group, addressed: false, age: 20.minutes)
    group.telegram_messages.create!(
      role: "user",
      addressed: true,
      text: "@media_bot what is this?",
      sender_name: "Ana",
      sent_at: 1.second.from_now
    )
    send_stub = stub_request(:post, "https://api.telegram.org/bot123:ABC/sendMessage")

    assert_enqueued_with(job: TelegramAgentTriggerJob, args: [ group, stuck ]) do
      TelegramMediaSweepJob.perform_now
    end

    assert_equal "failed", stuck.reload.media_status
    assert_equal "timed_out", stuck.media_error
    assert_not_requested send_stub
  end

  test "continues past an error on one stuck message" do
    first = create_media_message("photo", age: 20.minutes)
    second = create_media_message("photo", age: 20.minutes)
    send_stub = stub_request(:post, "https://api.telegram.org/bot123:ABC/sendMessage")
      .to_return(status: 200, body: { ok: true, result: {} }.to_json)

    original_fail = PrepareTelegramMediaJob.method(:fail_media!)
    PrepareTelegramMediaJob.stub :fail_media!, ->(msg, category) {
      raise StandardError, "boom" if msg.id == first.id
      original_fail.call(msg, category)
    } do
      TelegramMediaSweepJob.perform_now
    end

    assert_equal "pending", first.reload.media_status
    assert_equal "failed", second.reload.media_status
    assert_equal "timed_out", second.media_error
    assert_requested send_stub, times: 1
  end

  test "recovers a rejected follow-up wake on a later sweep without resending the failure notice or new inbound text" do
    stuck = create_media_message("voice", age: 16.minutes)
    @subscription.telegram_messages.create!(
      role: "user",
      text: "Are you there?",
      sender_name: "Daniel",
      sent_at: 1.second.from_now
    )
    send_stub = stub_request(:post, "https://api.telegram.org/bot123:ABC/sendMessage")
      .to_return(status: 200, body: { ok: true, result: {} }.to_json)
    failed_enqueue = Struct.new(:successfully_enqueued?).new(false)

    TelegramAgentTriggerJob.stub :perform_later, failed_enqueue do
      TelegramMediaSweepJob.perform_now
    end

    stuck.reload
    assert_equal "failed", stuck.media_status
    assert_equal "timed_out", stuck.media_error
    assert_nil stuck.wake_enqueued_at
    assert_requested send_stub, times: 1

    # Next sweep recovers the wake without new inbound text and without resending the notice.
    assert_enqueued_with(job: TelegramAgentTriggerJob, args: [ @subscription, stuck ]) do
      TelegramMediaSweepJob.perform_now
    end

    assert stuck.reload.wake_enqueued_at.present?
    assert_requested send_stub, times: 1

    # Subsequent sweep is a no-op.
    assert_no_enqueued_jobs only: TelegramAgentTriggerJob do
      TelegramMediaSweepJob.perform_now
    end
    assert_requested send_stub, times: 1
  end

  test "skips failed media whose later addressed messages were already delivered" do
    failed = create_media_message("photo", age: 2.hours, status: "failed", error: "too_large")
    later = @subscription.telegram_messages.create!(
      role: "user",
      text: "Already handled",
      sender_name: "Daniel",
      sent_at: 1.hour.ago
    )
    AgentRuntimeInteraction.create!(
      agent: @agent,
      trigger_kind: "telegram",
      conversation_obfuscated_id: @subscription.to_param,
      last_included_message_id: later.id,
      transport_status: 200,
      runtime_status: "ok",
      provider_auth_mode: "api_key",
      started_at: 1.hour.ago
    )
    send_stub = stub_request(:post, "https://api.telegram.org/bot123:ABC/sendMessage")

    assert_no_enqueued_jobs only: TelegramAgentTriggerJob do
      TelegramMediaSweepJob.perform_now
    end
    assert_nil failed.reload.wake_enqueued_at
    assert_not_requested send_stub
  end

  test "is scheduled every five minutes in production" do
    entry = YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true)
      .dig("production", "telegram_media_sweep")
    assert_equal "TelegramMediaSweepJob", entry["class"]
    assert_equal "default", entry["queue"]
    assert_equal "every 5 minutes", entry["schedule"]
  end

  private

  def create_media_message(kind, age:, subscription: @subscription, addressed: true, status: "pending", error: nil)
    label = { "photo" => "Photo", "voice" => "Voice message", "video" => "Video" }.fetch(kind)
    message = subscription.telegram_messages.create!(
      addressed: addressed,
      role: "user",
      text: "[#{label} — processing]",
      media_kind: kind,
      media_status: status,
      media_error: error,
      sender_name: "Daniel",
      telegram_message_id: SecureRandom.random_number(1_000_000),
      sent_at: age.ago
    )
    message.update_columns(created_at: age.ago)
    message
  end

end
