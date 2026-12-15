require "test_helper"
require "support/field_recording_helpers"

class FieldRecordings::ProbeJobTest < ActiveJob::TestCase

  include FieldRecordingHelpers

  setup do
    @account = accounts(:personal_account)
    @user = users(:user_1)
  end

  test "a readable recording is measured and admitted" do
    recording = claimed_recording(account: @account, user: @user)
    assert_enqueued_with(job: FieldRecordings::PlaybackJob, args: [ recording.id ]) do
      FieldRecordings::ProbeJob.perform_now(recording.id)
    end

    recording.reload
    assert recording.queued?
    assert recording.duration_ms.positive?
    assert_equal recording.duration_ms, recording.reservation.audio_ms
  end

  # Record now in a browser uploads MediaRecorder's streamed WebM, whose
  # container carries no duration. It was refused as "no audio" until the
  # probe fell back to the packet timestamps (Pepe, eLmbMj).
  test "a browser's streamed WebM with no container duration is measured from its packets" do
    path = file_fixture("streamed_audio.webm").to_s
    assert_nil FieldRecording::Probe.duration_ms(path), "the fixture must carry no container duration"

    blob = pinned_blob(account: @account, user: @user, fixture: "streamed_audio.webm")
    recording = FieldRecording::Upload.claim!(account: @account, user: @user, signed_id: blob.signed_id, attributes: {})
    FieldRecordings::ProbeJob.perform_now(recording.id)

    recording.reload
    assert recording.queued?, recording.failure_reason
    assert_in_delta 2_000, recording.duration_ms, 100
  end

  test "a file with no audio is rejected without using allowance" do
    blob = ActiveStorage::Blob.create_and_upload!(
      io: file_fixture("test.txt").open, filename: "fake.mp3", content_type: "audio/mpeg",
      metadata: { FieldRecording::Upload::METADATA_KEY => FieldRecording::Upload.pin_for(account: @account, user: @user) }
    )
    recording = FieldRecording::Upload.claim!(account: @account, user: @user, signed_id: blob.signed_id, attributes: {})
    FieldRecordings::ProbeJob.perform_now(recording.id)

    recording.reload
    assert recording.rejected?
    assert_equal FieldRecordings::ProbeJob::UNREADABLE, recording.failure_reason
    assert_nil recording.reservation
  end

  test "a discarded or already-probed recording is left alone" do
    recording = claimed_recording(account: @account, user: @user)
    recording.discard_and_settle!
    FieldRecordings::ProbeJob.perform_now(recording.id)
    assert recording.reload.probing?
    assert_nil recording.reservation

    probed = queued_recording(account: @account, user: @user)
    reservation = probed.reservation
    FieldRecording::Probe.stub(:duration_ms, ->(*) { flunk "an already-probed file is not read again" }) do
      assert_no_enqueued_jobs { FieldRecordings::ProbeJob.perform_now(probed.id) }
    end
    assert probed.reload.queued?
    assert_equal reservation, probed.reservation
  end

end
