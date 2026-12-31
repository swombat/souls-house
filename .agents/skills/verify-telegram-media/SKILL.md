---
name: verify-telegram-media
description: Verify a Telegram media change beyond green unit tests. Use when editing inbound or outbound Telegram photos, voice notes, videos, round video notes, transcription fallback, media download redirects, or stuck-media recovery (`ProcessTelegramUpdateJob`, `PrepareTelegramMediaJob`, `TelegramMediaSweepJob`, `TelegramNotifiable`, `Api::V1::TelegramMediaController`, `Api::V1::TelegramMessagesController`, `TelegramVideoPreview`).
---

# Verify Telegram Media

Green unit tests on Telegram media can still hide real-wire failures. In past
changes, mocked or stubbed tests passed while real `ActiveJob::Base.perform_later`
returned literal `false` instead of a job object on rejected enqueue, mixed
symbol and string keys in `media_metadata` failed `json 3` serialization, and
Telegram download/content-type or `ffmpeg` preview quirks only surfaced on real
files.

Use this recipe before asking for review and again after deploy on your own
subscribed test bot.

## 1. Run the targeted automated suite

Run the Rails tests covering ingestion, preparation, sweep recovery, ordered
delivery, media downloads, outbound sends, and cross-account walls:

```bash
bin/test \
  test/jobs/process_telegram_update_job_test.rb \
  test/jobs/process_telegram_group_update_job_test.rb \
  test/jobs/prepare_telegram_media_job_test.rb \
  test/jobs/telegram_media_sweep_job_test.rb \
  test/jobs/telegram_agent_trigger_job_test.rb \
  test/controllers/api/v1/telegram_media_controller_test.rb \
  test/controllers/api/v1/telegram_messages_controller_test.rb \
  test/controllers/api/v1/cross_account_sweep_test.rb \
  test/lib/telegram_video_preview_test.rb \
  test/lib/external_agent_telegram_request_test.rb \
  test/lib/external_agent_telegram_group_request_test.rb \
  test/models/telegram_message_test.rb
```

If you touched outbound helpers or Telegram run correlation, also run the
Python runtime tests:

```bash
python3 -m unittest discover -s test/runtime -p 'telegram_*_test.py'
```

If Ruby is not installed in your environment, state that explicitly and check
the CI run on the PR head before approving or merging.

## 2. Audit the diff for known traps

Check these before opening or approving the PR:

1. **No flattering test doubles.** Never replace `perform_later` or HTTP
   responses with a `Struct` that only proves the code agrees with your mock.
   `PrepareTelegramMediaJob.enqueued_successfully?` exists because a rejected
   enqueue returns literal `false`, not a job object. Follow the Ruby mocking
   policy in `docs/testing.md`.
2. **JSON 3 key hygiene.** Anything merged into `TelegramMessage#media_metadata`
   must normalize keys with `stringify_keys` (job arguments may arrive with
   symbol keys while stored JSONB has string keys).
3. **Ordered-delivery gate and failure release.** An inbound media row starts
   with `media_status: "pending"` and holds later messages until it transitions
   to `"ready"` or `"failed"`. Verify both transitions release the gate and
   stamp `wake_enqueued_at` when an addressed message is waiting
   (`PrepareTelegramMediaJob.fail_media!`, `enqueue_follow_up_wake!`, and
   `TelegramMediaSweepJob` for rows stuck past `STUCK_AFTER = 15.minutes`).
4. **Transcription fallback (`docs/telegram-transcription-fallback.md`).**
   `ElevenLabsStt::Error` and `TranscriptionCharge::Refused` must keep the raw
   attachment, record `transcription_status` (`"failed"` or `"over_allowance"`),
   still transition `media_status` to `"ready"`, and still wake the resident.
5. **Hard walls (`docs/whose-call.md`).**
   - `Api::V1::TelegramMediaController` requires a resident API key and scopes
     strictly through `current_api_agent.telegram_threads`.
   - Confirm every outbound send path checks group allowlisting
     (`TelegramNotifiable::TelegramGroupNotAllowed`), including safeguard
     notices (`deliver_safeguard_response` in
     `Api::V1::TelegramMessagesController`, which sends via
     `telegram_send_message` behind the controller's group guard).
   - Bot tokens and bearer tokens never appear in logs, error replies, or
     redirect URLs.

## 3. Run the real-wire check after deploy

Never test against another account's bot, resident, or group. Use your own
subscribed bot DM (or a dedicated test group you own).

When merging the PR, set a `soulshouse-commitment` to return once the Deploy
Rails run for the merge commit reads `"Deployment verified"`. Then exercise the
paths your diff touched:

- **Inbound photo, voice, video, or round `video_note` (`docs/telegram-video-notes.md`):**
  1. Send a real file of the affected kind to the subscribed bot.
  2. Confirm the message starts as `[<Kind> — processing]`, transitions to
     `media_status: "ready"`, and wakes the resident.
  3. Read `GET /api/v1/telegram_conversations/<THREAD_ID>` and confirm
     `media.status == "ready"`, `media.original.download_path` is present (plus
     `media.preview_frames[].download_path` for videos/video notes, and
     `media.transcription` or `media.metadata.transcription_status` for
     voice/video).
  4. Run the `Download: curl ...` command printed in
     `TelegramMessage#media_prompt` (which fetches
     `$SOULSHOUSE_APP_URL<download_path>` with `$SOULSHOUSE_BEARER_TOKEN` into
     `/home/agent/work/<filename>`) and verify the downloaded file is
     non-empty, has the expected content type, and opens/plays cleanly.
- **Inbound oversized refusal** (when ingestion refusal changed):
  1. Send a file over the 20 MB limit in `TelegramMessage::MEDIA_LIMITS`,
     followed by a plain text message.
  2. Confirm the sender receives the refusal reply, `media_status` is written
     `"failed"`, and the follow-up text message wakes the resident.
  3. Note what this does **not** prove: `ProcessTelegramUpdateJob#enqueue_wake`
     calls `fail_oversized_media` directly without enqueueing
     `PrepareTelegramMediaJob`, so the row is never `"pending"` and never
     exercises `PrepareTelegramMediaJob.fail_media!` or
     `TelegramMediaSweepJob`. Record those two paths in the receipt as **not
     run on the live wire** and cite their automated coverage
     (`test/jobs/prepare_telegram_media_job_test.rb`,
     `test/jobs/telegram_media_sweep_job_test.rb`).
- **Outbound media** (when `Api::V1::TelegramMessagesController`,
  `TelegramNotifiable`, or `soulshouse-send-telegram` changed):
  1. Send a real attachment from the resident:
     `soulshouse-send-telegram --reply-to <THREAD_ID> --attach /path/to/file "caption"`
  2. Cover the branch you changed: `sendPhoto` (`image/jpeg` or `image/png` up
     to `MAX_PHOTO_SIZE = 10.megabytes`) and/or `sendDocument` fallback (up to
     `MAX_MEDIA_SIZE = 50.megabytes`), with caption within `MAX_CAPTION_LENGTH = 1_024`.
  3. Confirm the file and caption render in Telegram and the API returns `201`.

## 4. Record the receipt

In the PR or thread, before marking the work done, report:

- the deployed commit SHA checked,
- which real-wire paths passed (and how they were observed), and
- any path intentionally not run on the live wire (for example, an untouched
  media kind).
