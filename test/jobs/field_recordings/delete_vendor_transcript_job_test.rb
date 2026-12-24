require "test_helper"
require "support/field_recording_helpers"

class FieldRecordings::DeleteVendorTranscriptJobTest < ActiveJob::TestCase

  include FieldRecordingHelpers

  setup do
    @recording = queued_recording(account: accounts(:personal_account), user: users(:user_1))
    @dispatch = @recording.claim_dispatch!
  end

  test "a known transcript is deleted and the deletion recorded" do
    @dispatch.learn_ids!(transcription_id: "tr_1")
    client = FakeScribe.new
    FieldRecordings::DeleteVendorTranscriptJob.perform_now(@dispatch.id, client:)

    assert_equal [ "tr_1" ], client.deleted
    assert @dispatch.reload.vendor_deleted_at
  end

  test "with no id the limitation is recorded, and learning the id later queues the deletion again" do
    FieldRecordings::DeleteVendorTranscriptJob.perform_now(@dispatch.id, client: FakeScribe.new)
    assert_equal FieldRecordingDispatch::NO_ID, @dispatch.reload.vendor_delete_error

    assert_enqueued_with(job: FieldRecordings::DeleteVendorTranscriptJob, args: [ @dispatch.id ]) do
      @dispatch.learn_ids!(transcription_id: "tr_late")
    end
    assert_nil @dispatch.reload.vendor_delete_error
  end

  test "a later null never erases a known id" do
    @dispatch.learn_ids!(request_id: "req_1", transcription_id: "tr_1")
    @dispatch.learn_ids!(request_id: nil, transcription_id: nil)
    @dispatch.learn_ids!(transcription_id: "tr_other")
    assert_equal [ "req_1", "tr_1" ], [ @dispatch.reload.request_id, @dispatch.transcription_id ]
  end

  test "a refused deletion is recorded without content" do
    @dispatch.learn_ids!(transcription_id: "tr_1")
    client = FakeScribe.new(delete_error: ElevenLabsScribe::PermanentError.new("Scribe returned 403: forbidden"))
    FieldRecordings::DeleteVendorTranscriptJob.perform_now(@dispatch.id, client:)

    assert_nil @dispatch.reload.vendor_deleted_at
    assert_match "403", @dispatch.vendor_delete_error
  end

  # The last try is the only chance: nothing sweeps a deletion that gave up.
  test "an outage at the vendor is retried for at least ten minutes, then recorded" do
    @dispatch.learn_ids!(transcription_id: "tr_1")
    client = FakeScribe.new(delete_error: ElevenLabsScribe::TransientError.new("Scribe returned 503"))
    started = Time.current
    job = FieldRecordings::DeleteVendorTranscriptJob.new(@dispatch.id, client:)

    # The fake client can't be serialised, so the same job is run again at
    # each time it asks for, instead of going through the queue.
    retries = []
    job.define_singleton_method(:enqueue) { |options = {}| retries << options[:wait] }
    loop do
      asked = retries.size
      job.perform_now
      break if retries.size == asked

      assert_nil @dispatch.reload.vendor_delete_error, "still trying"
      travel retries.last
    end

    assert_operator Time.current - started, :>=, 10.minutes
    assert_match "503", @dispatch.reload.vendor_delete_error
    assert_nil @dispatch.vendor_deleted_at
  end

  test "abandoned attempt, late id, no webhook: cleanup starts, waits through early 404s, then deletes" do
    @recording.attempt_failed!(@dispatch, "no result", permanent: false) # the sweep gave up; no id yet

    assert_enqueued_with(job: FieldRecordings::DeleteVendorTranscriptJob, args: [ @dispatch.id ]) do
      @recording.record_submission!(@dispatch, ElevenLabsScribe::Submission.new(request_id: "req_late", transcription_id: "tr_late"))
    end

    client = FakeScribe.new(delete_results: [ :not_found ])
    assert_enqueued_with(job: FieldRecordings::DeleteVendorTranscriptJob, args: [ @dispatch.id ]) do
      FieldRecordings::DeleteVendorTranscriptJob.perform_now(@dispatch.id, client:)
    end
    @dispatch.reload
    assert_nil @dispatch.vendor_deleted_at, "an early 404 is not proof of deletion"
    assert_equal 1, @dispatch.vendor_delete_attempts

    FieldRecordings::DeleteVendorTranscriptJob.perform_now(@dispatch.id, client:) # the transcript exists now
    assert @dispatch.reload.vendor_deleted_at
  end

  test "repeated 404s for an attempt we never accepted stop after a bounded number of tries, visibly" do
    @recording.attempt_failed!(@dispatch, "no result", permanent: false)
    @dispatch.learn_ids!(transcription_id: "tr_ghost")
    waits = [ 10.minutes, 30.minutes, 2.hours, 6.hours ]
    attempts = waits.size + 1
    client = FakeScribe.new(delete_results: [ :not_found ] * attempts)
    freeze_time

    waits.each do |wait|
      assert_enqueued_with(job: FieldRecordings::DeleteVendorTranscriptJob, args: [ @dispatch.id ], at: wait.from_now) do
        FieldRecordings::DeleteVendorTranscriptJob.perform_now(@dispatch.id, client:)
      end
    end
    assert_no_enqueued_jobs(only: FieldRecordings::DeleteVendorTranscriptJob) do
      FieldRecordings::DeleteVendorTranscriptJob.perform_now(@dispatch.id, client:)
    end

    @dispatch.reload
    assert_nil @dispatch.vendor_deleted_at
    assert_equal FieldRecordings::DeleteVendorTranscriptJob::NOT_FOUND, @dispatch.vendor_delete_error
    assert_equal attempts, client.deleted.size
  end

  test "a 404 for a transcript we accepted means it's already gone" do
    @recording.accept_transcript!(@dispatch, scribe_transcription(transcription_id: "tr_1"))
    FieldRecordings::DeleteVendorTranscriptJob.perform_now(@dispatch.id, client: FakeScribe.new(delete_results: [ :not_found ]))
    assert @dispatch.reload.vendor_deleted_at
  end

  test "abandoning an attempt whose id is already known queues its cleanup" do
    @dispatch.learn_ids!(transcription_id: "tr_known")
    assert_enqueued_with(job: FieldRecordings::DeleteVendorTranscriptJob, args: [ @dispatch.id ]) do
      @recording.attempt_failed!(@dispatch, "no result", permanent: false)
    end
  end

  test "discarded mid-flight with its id already known: superseded and cleaned up, no webhook needed" do
    @dispatch.learn_ids!(transcription_id: "tr_known")

    assert_enqueued_with(job: FieldRecordings::DeleteVendorTranscriptJob, args: [ @dispatch.id ]) do
      @recording.discard_and_settle!
    end
    assert_equal "superseded", @dispatch.reload.outcome

    FieldRecordings::DeleteVendorTranscriptJob.perform_now(@dispatch.id, client: FakeScribe.new)
    assert @dispatch.reload.vendor_deleted_at
  end

  test "discarded mid-flight, id arrives afterwards, no webhook: cleanup starts when the id lands" do
    @recording.discard_and_settle!
    assert_equal "superseded", @dispatch.reload.outcome

    assert_enqueued_with(job: FieldRecordings::DeleteVendorTranscriptJob, args: [ @dispatch.id ]) do
      @recording.record_submission!(@dispatch, ElevenLabsScribe::Submission.new(request_id: "r", transcription_id: "tr_late"))
    end
    FieldRecordings::DeleteVendorTranscriptJob.perform_now(@dispatch.id, client: FakeScribe.new)
    assert @dispatch.reload.vendor_deleted_at
  end

  test "discarding after success leaves the succeeded dispatch as it is" do
    @recording.accept_transcript!(@dispatch, scribe_transcription(transcription_id: "tr_1"))
    @recording.reload.discard_and_settle!
    assert_equal "succeeded", @dispatch.reload.outcome
  end

end
