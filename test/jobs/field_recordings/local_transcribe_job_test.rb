require "test_helper"
require "support/field_recording_helpers"

class FieldRecordings::LocalTranscribeJobTest < ActiveJob::TestCase

  include FieldRecordingHelpers

  # Stands in for LocalTranscription. `busy` is what /health says; `answer`
  # is what /transcribe returns or raises.
  class FakeLocal

    attr_reader :sent

    def initialize(busy: false, answer: nil)
      @busy = busy
      @answer = answer
      @sent = []
    end

    def busy?
      raise @busy if @busy.is_a?(Exception)
      @busy
    end

    def transcribe(path, duration_ms:, hotwords: [])
      @sent << { path:, duration_ms:, hotwords: }
      raise @answer if @answer.is_a?(Exception)
      @answer
    end

  end

  setup do
    @account = accounts(:personal_account)
    @user = users(:user_1)
    @recording = queued_recording(account: @account, user: @user)
  end

  def result(words: scribe_words([ "speaker_0", 0.0, 0.5, "hello" ], [ "speaker_1", 2.0, 2.6, "there" ]))
    LocalTranscription::Result.new(engine: "phonon-2.5-en", words:, overlap_spans: [ [ 1000, 1400 ] ], metrics: {})
  end

  test "a call the house transcribes is ready, with its engine, overlap and allowance consumed, and nothing at the vendor" do
    client = FakeLocal.new(answer: result)
    FieldRecordings::LocalTranscribeJob.perform_now(@recording.id, client:, enabled: true)

    @recording.reload
    assert @recording.ready?
    assert_equal "phonon-2.5-en", @recording.transcript_engine
    assert_equal [ [ 1000, 1400 ] ], @recording.overlap_spans
    assert_equal 0, @recording.dispatch_count, "no vendor attempt was used"
    dispatch = @recording.dispatches.sole
    assert_equal [ "phonon-2.5-en", "succeeded" ], [ dispatch.engine, dispatch.outcome ]
    assert_nil dispatch.transcription_id
    assert_equal "consumed", @recording.reservation.state
    assert_equal 0, FieldRecordingDispatch.exposure_ms(@account), "local audio isn't vendor exposure"
    assert_equal 60_000, client.sent.first[:duration_ms]
  end

  test "a recording the service declines goes to Scribe" do
    client = FakeLocal.new(answer: LocalTranscription::Ineligible.new(reason: "correlated_audio", metrics: {}))

    assert_enqueued_with(job: FieldRecordings::TranscribeJob, args: [ @recording.id ]) do
      FieldRecordings::LocalTranscribeJob.perform_now(@recording.id, client:, enabled: true)
    end
    @recording.reload
    assert @recording.queued?
    assert_equal "failed", @recording.dispatches.sole.outcome
    refute @recording.local_transcription_candidate?, "the next attempt is Scribe's"
  end

  test "a failure goes to Scribe" do
    client = FakeLocal.new(answer: LocalTranscription::Failed.new)

    assert_enqueued_with(job: FieldRecordings::TranscribeJob, args: [ @recording.id ]) do
      FieldRecordings::LocalTranscribeJob.perform_now(@recording.id, client:, enabled: true)
    end
    assert @recording.reload.queued?
    refute @recording.local_transcription_candidate?
  end

  test "busy before the upload waits and asks again, without claiming" do
    freeze_time
    client = FakeLocal.new(busy: true)

    # The count goes up by one each time: it is what ends the waiting.
    assert_enqueued_with(job: FieldRecordings::LocalTranscribeJob, args: [ @recording.id, { busy_waits: 8 } ], at: 1.minute.from_now) do
      FieldRecordings::LocalTranscribeJob.perform_now(@recording.id, busy_waits: 7, client:, enabled: true)
    end
    @recording.reload
    assert @recording.queued?
    assert_empty @recording.dispatches
    assert_empty client.sent
    assert_no_enqueued_jobs(only: FieldRecordings::TranscribeJob)
  end

  test "a 503 after the claim undoes the attempt and waits; it isn't a failure" do
    client = FakeLocal.new(answer: LocalTranscription::Busy.new)

    assert_enqueued_with(job: FieldRecordings::LocalTranscribeJob, args: [ @recording.id, { busy_waits: 8 } ]) do
      FieldRecordings::LocalTranscribeJob.perform_now(@recording.id, busy_waits: 7, client:, enabled: true)
    end
    @recording.reload
    assert @recording.queued?
    assert_empty @recording.dispatches
    assert @recording.local_transcription_candidate?
  end

  test "after waiting long enough, Scribe takes it" do
    client = FakeLocal.new(busy: true)

    assert_enqueued_with(job: FieldRecordings::TranscribeJob, args: [ @recording.id ]) do
      FieldRecordings::LocalTranscribeJob.perform_now(@recording.id, busy_waits: FieldRecordings::LocalTranscribeJob::MAX_BUSY_WAITS, client:, enabled: true)
    end
    refute @recording.reload.local_transcription_candidate?
  end

  test "a service that doesn't answer its health check sends the recording to Scribe" do
    client = FakeLocal.new(busy: LocalTranscription::Failed.new)

    assert_enqueued_with(job: FieldRecordings::TranscribeJob, args: [ @recording.id ]) do
      FieldRecordings::LocalTranscribeJob.perform_now(@recording.id, client:, enabled: true)
    end
    refute @recording.reload.local_transcription_candidate?
    assert_equal 0, FieldRecordingDispatch.exposure_ms(@account)
  end

  test "TranscribeJob routes a fresh recording here only when the house transcriber is on" do
    with_local_transcription do
      assert_enqueued_with(job: FieldRecordings::LocalTranscribeJob, args: [ @recording.id ]) do
        FieldRecordings::TranscribeJob.perform_now(@recording.id, client: FakeScribe.new, configured: true)
      end
      assert @recording.reload.queued?

      Setting.instance.update!(local_transcription_enabled: false)
      scribe = FakeScribe.new(submit: ElevenLabsScribe::Submission.new(request_id: "req_1", transcription_id: "tr_1"))
      FieldRecordings::TranscribeJob.perform_now(@recording.id, client: scribe, configured: true)
      assert_equal 1, scribe.submissions.size
    end
  end

  test "after a local attempt, TranscribeJob sends to Scribe" do
    FieldRecordings::LocalTranscribeJob.perform_now(@recording.id, client: FakeLocal.new(answer: LocalTranscription::Failed.new), enabled: true)

    with_local_transcription do
      scribe = FakeScribe.new(submit: ElevenLabsScribe::Submission.new(request_id: "req_1", transcription_id: "tr_1"))
      FieldRecordings::TranscribeJob.perform_now(@recording.id, client: scribe, configured: true)
      assert_equal 1, scribe.submissions.size
      assert_equal 1, @recording.reload.dispatch_count
    end
  end

  test "a house transcript queues name suggestions when they're on, as Scribe's does" do
    ENV["SOULSHOUSE_FIELD_SUGGESTIONS"] = "on"
    assert_enqueued_with(job: FieldRecordings::SuggestSpeakersJob, args: [ @recording.id ]) do
      FieldRecordings::LocalTranscribeJob.perform_now(@recording.id, client: FakeLocal.new(answer: result), enabled: true)
    end
    assert_no_enqueued_jobs(only: FieldRecordings::DeleteVendorTranscriptJob)
  ensure
    ENV.delete("SOULSHOUSE_FIELD_SUGGESTIONS")
  end

  test "speakers of a house transcript aren't used for voiceprints" do
    FieldRecordings::LocalTranscribeJob.perform_now(@recording.id, client: FakeLocal.new(answer: result), enabled: true)
    speaker = @recording.reload.speakers.first

    error = assert_raises(FieldVoiceprints::Sample::Refused) { FieldVoiceprints::Sample.segments_for(speaker) }
    assert_match "transcribed in the house", error.message
  end

  test "switched off while it waited: nothing is uploaded and Scribe takes it" do
    client = FakeLocal.new(answer: result)

    assert_enqueued_with(job: FieldRecordings::TranscribeJob, args: [ @recording.id ]) do
      FieldRecordings::LocalTranscribeJob.perform_now(@recording.id, client:, enabled: false)
    end
    assert_empty client.sent
    assert @recording.reload.queued?
    refute @recording.local_transcription_candidate?
  end

  private

  def with_local_transcription
    previous = ENV.to_h.slice("LOCAL_TRANSCRIPTION_URL", "LOCAL_TRANSCRIPTION_TOKEN")
    ENV["LOCAL_TRANSCRIPTION_URL"] = "http://souls-house-local-transcription:8080"
    ENV["LOCAL_TRANSCRIPTION_TOKEN"] = "t" * 32
    yield
  ensure
    %w[LOCAL_TRANSCRIPTION_URL LOCAL_TRANSCRIPTION_TOKEN].each { |key| previous.key?(key) ? ENV[key] = previous[key] : ENV.delete(key) }
  end

end
