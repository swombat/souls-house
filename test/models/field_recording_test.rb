require "test_helper"
require "support/field_recording_helpers"

class FieldRecordingTest < ActiveSupport::TestCase

  include FieldRecordingHelpers

  setup do
    @account = accounts(:personal_account)
    @user = users(:user_1)
    @account.update!(transcription_ms_limit_override: 2.hours.in_milliseconds)
  end

  def recording(**attributes) = claimed_recording(account: @account, user: @user, **attributes)

  test "an account with a site admin in it isn't held to the allowance" do
    limited = Account.create!(name: "Limited #{SecureRandom.hex(3)}", account_type: "team", granted_plan: "partners",
      transcription_ms_limit_override: 2.hours.in_milliseconds)
    limited.memberships.create!(user: users(:regular_user), role: "owner", confirmed_at: Time.current)
    assert_not limited.recording_unlimited?
    assert_equal 2.hours.in_milliseconds, limited.transcription_ms_limit

    limited.update!(transcription_ms_limit_override: nil)
    assert_equal 20.hours.in_milliseconds, limited.transcription_ms_limit, "Partners' hours when nothing overrides them"
    limited.update!(granted_plan: nil)
    assert_equal 5.hours.in_milliseconds, limited.transcription_ms_limit, "Companions' hours"
    limited.update!(granted_plan: "partners", transcription_ms_limit_override: 2.hours.in_milliseconds)

    limited.memberships.create!(user: users(:site_admin_user), role: "member", confirmed_at: Time.current)
    limited.reload
    assert limited.recording_unlimited?
    assert_equal Account::UNLIMITED_RECORDING_MS, limited.transcription_ms_limit
    assert FieldItems.allowance_json(limited)[:unlimited]

    r = claimed_recording(account: limited, user: users(:regular_user))
    assert_equal :admitted, r.admit!(50.hours.in_milliseconds)
  end

  test "an unconfirmed site admin doesn't lift the allowance" do
    account = Account.create!(name: "Pending #{SecureRandom.hex(3)}", account_type: "team")
    account.memberships.create!(user: users(:site_admin_user), role: "member", confirmed_at: nil)
    assert_not account.reload.recording_unlimited?
  end

  test "a recording starts probing and takes its title from the file" do
    r = recording
    assert r.probing?
    assert_equal "test_audio.webm", r.title
    assert_equal "human", r.uploader_kind
  end

  test "expected speakers is bounded by what the transcriber accepts" do
    r = recording
    r.expected_speakers = 33
    assert_not r.valid?
    r.expected_speakers = 0
    assert_not r.valid?
    r.expected_speakers = 3
    assert r.valid?
  end

  test "admission reserves allowance and queues when it fits" do
    r = recording
    assert_equal :admitted, r.admit!(1.hour.in_milliseconds)
    assert r.reload.queued?
    assert_equal 1.hour.in_milliseconds, r.duration_ms
    assert_equal "pending", r.reservation.state
  end

  test "admission refuses when the allowance is used, and reserves nothing" do
    reserve!(recording, 90.minutes.in_milliseconds, state: "consumed", consumed_at: 1.day.ago)
    r = recording

    assert_equal :rejected, r.admit!(1.hour.in_milliseconds)
    assert r.reload.rejected?
    assert_nil r.reservation
    assert_match "You have 30 m left in this 30-day window", r.failure_reason
  end

  test "a recording discarded while probing gets no reservation" do
    r = recording
    r.discard_and_settle!

    assert_equal :skipped, FieldRecording.find(r.id).admit!(60_000)
    assert_nil r.reload.reservation
  end

  test "admission is idempotent" do
    r = recording
    assert_equal :admitted, r.admit!(60_000)
    assert_equal :skipped, FieldRecording.find(r.id).admit!(60_000)
    assert_equal 1, FieldRecordingReservation.where(field_recording: r).count
  end

  test "discarding before anything was sent releases the allowance and clears the attempt" do
    r = recording
    r.admit!(60_000)
    r.update_columns(attempt_token: "abc")

    assert r.discard_and_settle!
    r.reload
    assert r.discarded?
    assert_nil r.attempt_token
    assert_equal "released", r.reservation.state
    assert_equal "discarded", r.reservation.release_reason
    assert_not r.discard_and_settle!
  end

  test "discarding after a dispatch went out consumes the allowance: the vendor work is paid for" do
    r = recording
    r.admit!(60_000)
    r.update_columns(status: "transcribing", attempt_token: "abc", dispatch_count: 1)

    assert r.discard_and_settle!
    reservation = r.reload.reservation
    assert_equal "consumed", reservation.state
    assert reservation.consumed_at
    assert_nil r.attempt_token
  end

  test "discarding after consumption leaves it consumed" do
    r = recording
    r.admit!(60_000)
    r.reservation.consume!

    r.discard_and_settle!
    assert_equal "consumed", r.reload.reservation.state
  end

  test "discarding keeps the row and the bytes" do
    r = recording
    blob = r.audio.blob
    r.discard_and_settle!
    assert FieldRecording.exists?(r.id)
    assert ActiveStorage::Blob.exists?(blob.id)
    assert_not_includes @account.field_recordings.kept, r
  end

  test "a failed recording can be tried again from the same blob" do
    r = recording(expected_speakers: 2, note: "the long call")
    r.update_columns(status: "failed")

    again = r.retry!(by: @user)
    assert again.probing?
    assert_equal r.audio.blob, again.audio.blob
    assert_equal r, again.retried_from
    assert_equal 2, again.expected_speakers
    assert_equal "the long call", again.note
  end

  test "only failed or rejected recordings that are kept can be tried again" do
    r = recording
    assert_raises(FieldRecording::NotRetryable) { r.retry!(by: @user) }

    r.update_columns(status: "failed")
    r.discard_and_settle!
    assert_raises(FieldRecording::NotRetryable) { FieldRecording.find(r.id).retry!(by: @user) }
  end

  test "destroying an account with an original and its retry works whichever goes first" do
    account = Account.create!(name: "Leaving", account_type: "team")
    original = claimed_recording(account:, user: @user)
    original.update_columns(status: "failed")
    again = original.retry!(by: @user)

    assert_nothing_raised { account.destroy! }
    assert_not FieldRecording.exists?(original.id)
    assert_not FieldRecording.exists?(again.id)
  end

  test "destroying the original leaves the retry with no back-reference" do
    original = recording
    original.update_columns(status: "failed")
    again = original.retry!(by: @user)

    original.destroy!
    assert_nil again.reload.retried_from_id
  end

  test "a rejected recording whose audio was swept keeps an editable title, but can't be retried" do
    r = recording
    r.update_columns(status: "rejected", updated_at: 25.hours.ago)
    FieldRecordings::OrphanSweepJob.perform_now
    r.reload
    assert_not r.audio.attached?

    assert r.update(title: "Renamed after the sweep", note: "still here")
    assert_raises(FieldRecording::NotRetryable) { r.retry!(by: @user) }
  end

  def house_transcribed(**attributes)
    r = ready_recording(account: @account, user: @user, **attributes)
    r.update_columns(transcript_engine: "phonon-2.5-en")
    r
  end

  test "re-transcribing with Scribe makes a copy from the same blob that skips the house's engine" do
    original = house_transcribed(title: "Call with Bob", note: "the long call", expected_speakers: 3)
    words = original.transcript_words

    copy = original.retranscribe_with_scribe!(by: @user)

    assert copy.probing?
    assert_equal original.audio.blob, copy.audio.blob
    assert_equal original, copy.retried_from
    assert_equal "Call with Bob (Scribe)", copy.title
    assert_equal "the long call", copy.note
    assert_equal 3, copy.expected_speakers
    assert_equal "scribe", copy.transcribe_with
    assert_equal 0, copy.shares.count

    copy.admit!(60_000)
    copy.reload
    assert copy.queued?
    assert_not copy.local_transcription_candidate?, "a Scribe copy never goes to the house's engine"
    assert copy.claim_dispatch!, "it is claimed as a Scribe dispatch"

    original.reload
    assert original.ready?
    assert_equal "phonon-2.5-en", original.transcript_engine
    assert_equal words, original.transcript_words
  end

  test "a fresh recording is still a local candidate; only the copy is steered to Scribe" do
    assert queued_recording(account: @account, user: @user).local_transcription_candidate?
  end

  test "only a kept, ready transcript made by another engine can be re-transcribed with Scribe" do
    scribe_made = ready_recording(account: @account, user: @user)
    assert_not scribe_made.retranscribable_with_scribe?
    assert_raises(FieldRecording::NotRetranscribable) { scribe_made.retranscribe_with_scribe!(by: @user) }

    waiting = queued_recording(account: @account, user: @user)
    assert_raises(FieldRecording::NotRetranscribable) { waiting.retranscribe_with_scribe!(by: @user) }

    discarded = house_transcribed
    discarded.discard_and_settle!
    assert_raises(FieldRecording::NotRetranscribable) do
      FieldRecording.find(discarded.id).retranscribe_with_scribe!(by: @user)
    end
  end

  test "a long title still fits once the copy is marked" do
    copy = house_transcribed(title: "x" * 200).retranscribe_with_scribe!(by: @user)
    assert copy.title.end_with?(" (Scribe)")
    assert_operator copy.title.length, :<=, 200
  end

  test "transcribe_with accepts only scribe or nothing" do
    r = recording
    r.transcribe_with = "phonon-2.5-en"
    assert_not r.valid?
    r.transcribe_with = nil
    assert r.valid?
  end

  test "trying a failed Scribe copy again keeps it on Scribe" do
    admin = users(:site_admin_user)
    copy = house_transcribed.retranscribe_with_scribe!(by: admin)
    copy.update_columns(status: "failed")

    again = copy.retry!(by: admin)
    assert_equal "scribe", again.transcribe_with
    again.admit!(60_000)
    assert_not again.reload.local_transcription_candidate?
  end

  test "only a site admin may try a failed Scribe copy again, since it is paid for again" do
    copy = house_transcribed.retranscribe_with_scribe!(by: users(:site_admin_user))
    copy.update_columns(status: "rejected")

    assert_not copy.retryable_by?(@user)
    assert_not copy.retryable_by?(nil)
    assert_not copy.retryable_by?(agents(:research_assistant))
    assert_no_difference -> { FieldRecording.count } do
      assert_raises(FieldRecording::NotRetryable) { copy.retry!(by: @user) }
    end
    assert copy.retryable_by?(users(:site_admin_user))
  end

  test "anyone in the Field may still try an ordinary recording again" do
    r = recording
    r.update_columns(status: "failed")
    assert r.retryable_by?(@user)
  end

  test "trying an ordinary recording again leaves it free to go to the house's engine" do
    r = recording
    r.update_columns(status: "failed")
    assert_nil r.retry!(by: @user).transcribe_with
  end

end
