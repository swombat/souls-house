require "test_helper"
require "webmock/minitest"
require "open3"

class PrepareTelegramMediaJobTest < ActiveSupport::TestCase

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

  test "downloads, validates, and attaches a photo before enqueueing the wake" do
    message = create_media_message("photo")
    stub_telegram_download("photo/file.png", file_fixture("test_image.png").binread)

    assert_enqueued_with(job: TelegramAgentTriggerJob) do
      PrepareTelegramMediaJob.perform_now(message, "photo-file", { "width" => 64, "height" => 64 })
    end

    message.reload
    assert_equal "ready", message.media_status
    assert message.media.attached?
    assert_equal "image/png", message.media.content_type
    assert_equal "[Photo]", message.text
    assert message.wake_enqueued_at.present?
  end

  test "repairs a ready message whose wake was not stamped" do
    message = create_media_message("photo")
    message.update!(media_status: "ready", text: "[Photo]")

    assert_enqueued_with(job: TelegramAgentTriggerJob) do
      PrepareTelegramMediaJob.perform_now(message, "unused")
    end

    assert message.reload.wake_enqueued_at.present?
  end

  test "maps Telegram file-too-big to a permanent size failure without a wake" do
    message = create_media_message("video")
    stub_request(:post, "https://api.telegram.org/bot123:ABC/getFile")
      .to_return(status: 200, body: { ok: false, description: "Bad Request: file is too big" }.to_json)
    stub_request(:post, "https://api.telegram.org/bot123:ABC/sendMessage")
      .to_return(status: 200, body: { ok: true, result: {} }.to_json)

    assert_no_enqueued_jobs only: TelegramAgentTriggerJob do
      PrepareTelegramMediaJob.perform_now(message, "large-video")
    end

    message.reload
    assert_equal "failed", message.media_status
    assert_equal "too_large", message.media_error
  end

  test "a failed media download wakes a later message that was waiting behind it" do
    message = create_media_message("video")
    @subscription.telegram_messages.create!(
      role: "user",
      text: "Did the video arrive?",
      sender_name: "Daniel",
      sent_at: 1.second.from_now
    )
    stub_request(:post, "https://api.telegram.org/bot123:ABC/getFile")
      .to_return(status: 200, body: { ok: false, description: "Bad Request: file is too big" }.to_json)
    stub_request(:post, "https://api.telegram.org/bot123:ABC/sendMessage")
      .to_return(status: 200, body: { ok: true, result: {} }.to_json)

    assert_enqueued_with(job: TelegramAgentTriggerJob, args: [ @subscription, message ]) do
      PrepareTelegramMediaJob.perform_now(message, "large-video")
    end

    assert_equal "failed", message.reload.media_status
  end

  test "a voice message is counted against the home account's transcription allowance" do
    message = create_media_message("voice")
    stub_telegram_download("voice/file.webm", file_fixture("test_audio.webm").binread)

    ElevenLabsStt.stub :transcribe, "Machine words" do
      PrepareTelegramMediaJob.perform_now(message, "voice-file")
    end

    charge = TranscriptionCharge.find_by!(source: "telegram", source_key: message.id.to_s, retry: false)
    assert_equal @agent.account, charge.account
    assert_operator charge.audio_ms, :>, 0
  end

  test "a voice message over the allowance is kept but not sent to the transcriber" do
    message = create_media_message("voice")
    stub_telegram_download("voice/file.webm", file_fixture("test_audio.webm").binread)
    sent = false

    TranscriptionCharge.stub :admit!, ->(**) { raise TranscriptionCharge::Refused, "no room" } do
      ElevenLabsStt.stub :transcribe, ->(*, **) { sent = true; "Words" } do
        PrepareTelegramMediaJob.perform_now(message, "voice-file")
      end
    end

    message.reload
    assert_not sent
    assert message.media.attached?
    assert_nil message.transcription
    assert_equal "over_allowance", message.media_metadata["transcription_status"]
  end

  test "voice metadata from the update and the stored row keep one key each" do
    message = create_media_message("voice")
    message.update!(media_metadata: { "duration" => 274 })
    stub_telegram_download("voice/file.webm", file_fixture("test_audio.webm").binread)

    ElevenLabsStt.stub :transcribe, "Words" do
      PrepareTelegramMediaJob.perform_now(message, "voice-file", { duration: 274 })
    end

    assert_equal "ready", message.media_status
    assert_equal [ "duration" ], message.media_metadata.keys.map(&:to_s).grep("duration")
    assert message.media_metadata.keys.all?(String)
  end

  test "voice transcription receives detected filename and content type" do
    message = create_media_message("voice", caption: "Listen")
    stub_telegram_download("voice/file.webm", file_fixture("test_audio.webm").binread)
    received = nil

    ElevenLabsStt.stub :transcribe, ->(upload, **) {
      received = [ upload.original_filename, upload.content_type ]
      "Machine words"
    } do
      PrepareTelegramMediaJob.perform_now(message, "voice-file")
    end

    message.reload
    assert_equal [ "telegram-voice-#{message.id}.webm", "audio/webm" ], received
    assert_equal "Machine words", message.transcription
    assert_equal "Listen\n\nTranscription: Machine words", message.text
  end

  test "voice transcription gets the resident's home account glossary, not another account's" do
    TranscriptionGlossary.new(@agent.account).add!("Homeword", by: users(:user_1))
    other = Account.where.not(id: @agent.account_id).first
    TranscriptionGlossary.new(other).add!("Elsewhere-term", by: users(:user_1))
    message = create_media_message("voice")
    stub_telegram_download("voice/file.webm", file_fixture("test_audio.webm").binread)
    received = nil

    ElevenLabsStt.stub :transcribe, ->(_upload, keyterms:) { received = keyterms; "Words" } do
      PrepareTelegramMediaJob.perform_now(message, "voice-file")
    end

    assert_includes received, "Homeword"
    assert_not_includes received, "Elsewhere-term"
  end

  test "empty successful voice transcription remains absent rather than failed" do
    message = create_media_message("voice")
    stub_telegram_download("voice/file.webm", file_fixture("test_audio.webm").binread)

    ElevenLabsStt.stub :transcribe, nil do
      PrepareTelegramMediaJob.perform_now(message, "voice-file")
    end

    message.reload
    assert_nil message.transcription
    assert_nil message.media_metadata["transcription_status"]
    assert_equal "[Voice message]", message.text
  end

  test "voice transcription failure keeps the original and reaches ready" do
    message = create_media_message("voice")
    stub_telegram_download("voice/file.webm", file_fixture("test_audio.webm").binread)

    ElevenLabsStt.stub :transcribe, ->(*) { raise ElevenLabsStt::Error, "no service" } do
      PrepareTelegramMediaJob.perform_now(message, "voice-file")
    end

    message.reload
    assert_equal "ready", message.media_status
    assert message.media.attached?
    assert_equal "failed", message.media_metadata["transcription_status"]
  end

  test "voice read timeout keeps raw media ready and enqueues a wake without later messages" do
    message = create_media_message("voice")
    stub_telegram_download("voice/file.webm", file_fixture("test_audio.webm").binread)
    stub_request(:post, ElevenLabsStt::API_URL).to_raise(Net::ReadTimeout)

    Rails.application.credentials.stub(:dig, "test-api-key") do
      assert_enqueued_with(job: TelegramAgentTriggerJob, args: [ @subscription, message ]) do
        PrepareTelegramMediaJob.perform_now(message, "voice-file")
      end
    end

    message.reload
    assert_equal "ready", message.media_status
    assert message.media.attached?
    assert_nil message.transcription
    assert_equal "failed", message.media_metadata["transcription_status"]
    assert message.wake_enqueued_at.present?
  end

  test "video retry replaces ordered preview frames instead of appending" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "sample.mp4")
      generate_video(path)
      message = create_media_message("video")
      stub_telegram_download("video/file.mp4", File.binread(path))

      PrepareTelegramMediaJob.perform_now(message, "video-file")
      first_count = message.reload.preview_frames.count
      assert_operator first_count, :>, 0

      message.update!(media_status: "pending", wake_enqueued_at: nil)
      PrepareTelegramMediaJob.perform_now(message, "video-file")

      message.reload
      assert_equal first_count, message.preview_frames.count
      assert_equal message.media_metadata["preview_timestamps"].sort,
        message.media_metadata["preview_timestamps"]
      assert_equal false, message.media_metadata["has_audio"]
    end
  end

  test "group media nobody addressed is prepared without a wake" do
    group = context_group
    message = create_media_message("photo", subscription: group, addressed: false)
    stub_telegram_download("photo/file.png", file_fixture("test_image.png").binread)

    assert_no_enqueued_jobs only: TelegramAgentTriggerJob do
      PrepareTelegramMediaJob.perform_now(message, "photo-file", {})
    end
    assert_equal "ready", message.reload.media_status
  end

  test "group media nobody addressed wakes the mention that waited behind it" do
    group = context_group
    message = create_media_message("photo", subscription: group, addressed: false)
    group.telegram_messages.create!(role: "user", text: "@media_bot what is this?", sender_name: "Ana", sent_at: Time.current)
    stub_telegram_download("photo/file.png", file_fixture("test_image.png").binread)

    assert_enqueued_with(job: TelegramAgentTriggerJob) do
      PrepareTelegramMediaJob.perform_now(message, "photo-file", {})
    end
  end

  test "group media nobody addressed fails without a word in the group" do
    group = context_group
    message = create_media_message("photo", subscription: group, addressed: false)
    stub_telegram_download("photo/file.txt", "not an image")
    send = stub_request(:post, "https://api.telegram.org/bot123:ABC/sendMessage")

    PrepareTelegramMediaJob.perform_now(message, "photo-file", {})

    assert_equal "failed", message.reload.media_status
    assert_not_requested send
  end

  test "unexpected error fails pending media, notifies sender, wakes later message, and re-raises" do
    message = create_media_message("voice")
    @subscription.telegram_messages.create!(
      role: "user",
      text: "Did you hear that?",
      sender_name: "Daniel",
      sent_at: 1.second.from_now
    )
    stub_telegram_download("voice/file.webm", file_fixture("test_audio.webm").binread)
    send_stub = stub_request(:post, "https://api.telegram.org/bot123:ABC/sendMessage")
      .to_return(status: 200, body: { ok: true, result: {} }.to_json)

    ElevenLabsStt.stub :transcribe, ->(*) { raise RuntimeError, "unexpected boom" } do
      assert_enqueued_with(job: TelegramAgentTriggerJob, args: [ @subscription, message ]) do
        assert_raises(RuntimeError) do
          PrepareTelegramMediaJob.perform_now(message, "voice-file")
        end
      end
    end

    message.reload
    assert_equal "failed", message.media_status
    assert_equal "unexpected_error", message.media_error
    assert_equal "[Voice message could not be received]", message.text
    assert_requested send_stub, times: 1
  end

  test "transient download error preserves retry_on without failing pending media" do
    message = create_media_message("photo")
    stub_request(:post, "https://api.telegram.org/bot123:ABC/getFile").to_timeout
    send_stub = stub_request(:post, "https://api.telegram.org/bot123:ABC/sendMessage")

    assert_enqueued_with(job: PrepareTelegramMediaJob) do
      PrepareTelegramMediaJob.perform_now(message, "photo-file")
    end

    message.reload
    assert_equal "pending", message.media_status
    assert_nil message.media_error
    assert_not_requested send_stub
  end

  test "wake enqueue error preserves retry_on without failing ready media" do
    message = create_media_message("photo")
    stub_telegram_download("photo/file.png", file_fixture("test_image.png").binread)
    send_stub = stub_request(:post, "https://api.telegram.org/bot123:ABC/sendMessage")
    failed_enqueue = Struct.new(:successfully_enqueued?).new(false)

    TelegramAgentTriggerJob.stub :perform_later, failed_enqueue do
      assert_enqueued_with(job: PrepareTelegramMediaJob) do
        PrepareTelegramMediaJob.perform_now(message, "photo-file")
      end
    end

    message.reload
    assert_equal "ready", message.media_status
    assert_nil message.media_error
    assert_nil message.wake_enqueued_at
    assert_not_requested send_stub
  end

  test "already-failed media is skipped without downloading or waking" do
    message = create_media_message("photo")
    message.update!(media_status: "failed", media_error: "timed_out", text: "[Photo could not be received]")
    get_file_stub = stub_request(:post, "https://api.telegram.org/bot123:ABC/getFile")

    assert_no_enqueued_jobs only: TelegramAgentTriggerJob do
      PrepareTelegramMediaJob.perform_now(message, "photo-file")
    end

    assert_not_requested get_file_stub
    assert_equal "failed", message.reload.media_status
    assert_equal "timed_out", message.media_error
  end

  test "late job finishing after timeout sweep does not overwrite failed or wake twice" do
    message = create_media_message("voice")
    message.update_columns(created_at: 20.minutes.ago)
    @subscription.telegram_messages.create!(
      role: "user",
      text: "Following up after the voice note",
      sender_name: "Daniel",
      sent_at: 1.second.from_now
    )
    stub_telegram_download("voice/file.webm", file_fixture("test_audio.webm").binread)
    send_stub = stub_request(:post, "https://api.telegram.org/bot123:ABC/sendMessage")
      .to_return(status: 200, body: { ok: true, result: {} }.to_json)

    # Simulate the timeout sweep winning the race while PrepareTelegramMediaJob is mid-flight.
    ElevenLabsStt.stub :transcribe, ->(*) {
      TelegramMediaSweepJob.perform_now
      "Late transcription"
    } do
      assert_enqueued_jobs 1, only: TelegramAgentTriggerJob do
        PrepareTelegramMediaJob.perform_now(message, "voice-file")
      end
    end

    message.reload
    assert_equal "failed", message.media_status
    assert_equal "timed_out", message.media_error
    assert_equal "[Voice message could not be received]", message.text
    assert message.wake_enqueued_at.present?
    assert_requested send_stub, times: 1
  end

  test "late job crashing after timeout sweep does not send a second failure notice or wake" do
    message = create_media_message("voice")
    message.update_columns(created_at: 20.minutes.ago)
    @subscription.telegram_messages.create!(
      role: "user",
      text: "Still waiting",
      sender_name: "Daniel",
      sent_at: 1.second.from_now
    )
    stub_telegram_download("voice/file.webm", file_fixture("test_audio.webm").binread)
    send_stub = stub_request(:post, "https://api.telegram.org/bot123:ABC/sendMessage")
      .to_return(status: 200, body: { ok: true, result: {} }.to_json)

    ElevenLabsStt.stub :transcribe, ->(*) {
      TelegramMediaSweepJob.perform_now
      raise RuntimeError, "late crash"
    } do
      assert_enqueued_jobs 1, only: TelegramAgentTriggerJob do
        assert_raises(RuntimeError) do
          PrepareTelegramMediaJob.perform_now(message, "voice-file")
        end
      end
    end

    message.reload
    assert_equal "failed", message.media_status
    assert_equal "timed_out", message.media_error
    assert_requested send_stub, times: 1
  end

  test "dirty record during unexpected error still fails media on a fresh row without masking the error" do
    message = create_media_message("voice")
    @subscription.telegram_messages.create!(
      role: "user",
      text: "Waiting on this voice note",
      sender_name: "Daniel",
      sent_at: 1.second.from_now
    )
    stub_telegram_download("voice/file.webm", file_fixture("test_audio.webm").binread)
    send_stub = stub_request(:post, "https://api.telegram.org/bot123:ABC/sendMessage")
      .to_return(status: 200, body: { ok: true, result: {} }.to_json)

    ElevenLabsStt.stub :transcribe, ->(*) {
      message.assign_attributes(transcription: "unsaved partial write")
      raise ActiveRecord::StatementInvalid, "simulated write failure"
    } do
      assert_enqueued_with(job: TelegramAgentTriggerJob, args: [ @subscription, message ]) do
        error = assert_raises(ActiveRecord::StatementInvalid) do
          PrepareTelegramMediaJob.perform_now(message, "voice-file")
        end
        assert_equal "simulated write failure", error.message
      end
    end

    assert message.changed?
    message.reload
    assert_equal "failed", message.media_status
    assert_equal "unexpected_error", message.media_error
    assert_equal "[Voice message could not be received]", message.text
    assert message.wake_enqueued_at.present?
    assert_requested send_stub, times: 1
  end

  test "notification failure does not block releasing the follow-up wake" do
    message = create_media_message("photo")
    @subscription.telegram_messages.create!(
      role: "user",
      text: "Did you see that?",
      sender_name: "Daniel",
      sent_at: 1.second.from_now
    )
    stub_telegram_download("photo/file.txt", "not an image")
    stub_request(:post, "https://api.telegram.org/bot123:ABC/sendMessage")
      .to_raise(Net::ReadTimeout)

    assert_enqueued_with(job: TelegramAgentTriggerJob, args: [ @subscription, message ]) do
      PrepareTelegramMediaJob.perform_now(message, "photo-file")
    end

    message.reload
    assert_equal "failed", message.media_status
    assert_equal "invalid_media", message.media_error
    assert message.wake_enqueued_at.present?
  end

  test "permanent error with rejected follow-up wake retries wake without resending failure notice" do
    message = create_media_message("photo")
    @subscription.telegram_messages.create!(
      role: "user",
      text: "Waiting after bad photo",
      sender_name: "Daniel",
      sent_at: 1.second.from_now
    )
    stub_telegram_download("photo/file.txt", "not an image")
    send_stub = stub_request(:post, "https://api.telegram.org/bot123:ABC/sendMessage")
      .to_return(status: 200, body: { ok: true, result: {} }.to_json)
    failed_enqueue = Struct.new(:successfully_enqueued?).new(false)

    TelegramAgentTriggerJob.stub :perform_later, failed_enqueue do
      assert_enqueued_with(job: PrepareTelegramMediaJob) do
        PrepareTelegramMediaJob.perform_now(message, "photo-file")
      end
    end

    message.reload
    assert_equal "failed", message.media_status
    assert_equal "invalid_media", message.media_error
    assert_nil message.wake_enqueued_at
    assert_requested send_stub, times: 1

    # Retry recovers the follow-up wake with no new inbound text and no second notice.
    assert_enqueued_with(job: TelegramAgentTriggerJob, args: [ @subscription, message ]) do
      PrepareTelegramMediaJob.perform_now(message, "photo-file")
    end

    assert message.reload.wake_enqueued_at.present?
    assert_requested send_stub, times: 1
  end

  test "unexpected error with rejected follow-up wake re-raises original error and recovers on sweep without new text" do
    message = create_media_message("voice")
    @subscription.telegram_messages.create!(
      role: "user",
      text: "Still waiting after crash",
      sender_name: "Daniel",
      sent_at: 1.second.from_now
    )
    stub_telegram_download("voice/file.webm", file_fixture("test_audio.webm").binread)
    send_stub = stub_request(:post, "https://api.telegram.org/bot123:ABC/sendMessage")
      .to_return(status: 200, body: { ok: true, result: {} }.to_json)
    failed_enqueue = Struct.new(:successfully_enqueued?).new(false)

    ElevenLabsStt.stub :transcribe, ->(*) { raise RuntimeError, "unexpected crash" } do
      TelegramAgentTriggerJob.stub :perform_later, failed_enqueue do
        error = assert_raises(RuntimeError) do
          PrepareTelegramMediaJob.perform_now(message, "voice-file")
        end
        assert_equal "unexpected crash", error.message
      end
    end

    message.reload
    assert_equal "failed", message.media_status
    assert_equal "unexpected_error", message.media_error
    assert_nil message.wake_enqueued_at
    assert_requested send_stub, times: 1

    # Sweep recovers the stranded wake without new inbound text or a second notice.
    assert_enqueued_with(job: TelegramAgentTriggerJob, args: [ @subscription, message ]) do
      TelegramMediaSweepJob.perform_now
    end

    assert message.reload.wake_enqueued_at.present?
    assert_requested send_stub, times: 1
  end

  private

  def context_group
    group = @agent.telegram_groups.create!(telegram_chat_id: -100_44, title: "MGL")
    group.allow!(by: users(:user_1))
    group
  end

  def create_media_message(kind, caption: nil, subscription: @subscription, addressed: true)
    label = { "photo" => "Photo", "voice" => "Voice message", "video" => "Video" }.fetch(kind)
    subscription.telegram_messages.create!(
      addressed: addressed,
      role: "user",
      text: [ caption, "[#{label} — processing]" ].compact.join("\n\n"),
      caption: caption,
      media_kind: kind,
      media_status: "pending",
      sender_name: "Daniel",
      telegram_message_id: SecureRandom.random_number(1_000_000),
      sent_at: Time.current
    )
  end

  def stub_telegram_download(file_path, bytes)
    stub_request(:post, "https://api.telegram.org/bot123:ABC/getFile")
      .to_return(status: 200, body: { ok: true, result: { file_path: file_path } }.to_json)
    stub_request(:get, "https://api.telegram.org/file/bot123:ABC/#{file_path}")
      .to_return(status: 200, body: bytes)
  end

  def generate_video(path)
    _stdout, stderr, status = Open3.capture3(
      "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
      "-f", "lavfi", "-i", "testsrc=size=160x120:rate=2",
      "-t", "1", "-c:v", "mpeg4", path
    )
    assert status.success?, stderr
  end

end
