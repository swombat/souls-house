# Sends an admitted recording to the house's own transcriber (jMAQOj), one
# recording at a time across the house, because the service runs one job at a
# time on four threads and must not starve residents.
#
# Busy is not failure: the service is still finishing something (after a
# deploy, the run this job started before it was killed), so the recording
# waits and asks again. Paying for Scribe because of a queue would defeat
# the point. Anything else that goes wrong, and a recording the service
# declines, is handed back to TranscribeJob, which sends it to Scribe.
module FieldRecordings
  class LocalTranscribeJob < ApplicationJob

    queue_as :default
    limits_concurrency to: 1, key: "local-transcription", duration: 4.hours

    BUSY_WAIT = 1.minute
    # About two hours of waiting: longer than the longest local run should
    # take. Past that, something is wrong with the service and Scribe is
    # the safer place.
    MAX_BUSY_WAITS = 120

    def perform(recording_id, busy_waits: 0, client: LocalTranscription, enabled: LocalTranscription.enabled?)
      recording = FieldRecording.find_by(id: recording_id)
      return unless recording
      # Turned off in Site Admin (or unconfigured) while this job waited:
      # nothing is uploaded, and the recording goes to Scribe (Mira, #1306).
      return give_up(recording) unless enabled

      if client.busy?
        return wait_or_give_up(recording, busy_waits)
      end

      dispatch = recording.claim_local_dispatch!(engine: LocalTranscription::ENGINE_PREFIX)
      return unless dispatch

      outcome = recording.audio.blob.open do |file|
        client.transcribe(file.path, duration_ms: recording.duration_ms,
          hotwords: TranscriptionGlossary.keyterms_for(recording.account))
      end

      case outcome
      when LocalTranscription::Result
        dispatch.update!(engine: outcome.engine)
        accepted = recording.accept_transcript!(dispatch, {
          "words" => outcome.words, "overlap_spans" => outcome.overlap_spans, "language_code" => "eng"
        })
        # As TranscriptReceiver does for Scribe's. Its other steps don't apply:
        # nothing is at the vendor, and these voices aren't recognised yet.
        SuggestSpeakersJob.perform_later(recording.id) if accepted == :accepted && FieldSuggestions.enabled?
      when LocalTranscription::Ineligible
        hand_back(recording, dispatch, "Not a split-channel English call (#{outcome.reason}).")
      end
    rescue LocalTranscription::Busy
      if dispatch && recording.release_local_attempt!(dispatch) == :released
        wait_or_give_up(recording, busy_waits)
      end
    rescue LocalTranscription::Failed, ActiveStorage::FileNotFoundError, ActiveStorage::IntegrityError
      if dispatch
        hand_back(recording, dispatch, "The house transcriber couldn't finish this recording.")
      elsif recording&.queued?
        # The service didn't answer its health check: nothing was claimed,
        # so this recording simply goes to Scribe instead.
        give_up(recording)
      end
    end

    private

    def wait_or_give_up(recording, busy_waits)
      if busy_waits < MAX_BUSY_WAITS
        self.class.set(wait: BUSY_WAIT).perform_later(recording.id, busy_waits: busy_waits + 1)
      else
        give_up(recording)
      end
    end

    # Nothing local was attempted; Scribe takes it. Marking the attempt
    # first is what stops TranscribeJob routing it straight back here.
    def give_up(recording)
      recording.with_lock do
        next unless recording.kept? && recording.queued? && !recording.dispatches.exists?

        recording.dispatches.create!(attempt_token: SecureRandom.urlsafe_base64(24), account: recording.account,
          audio_ms: 0, engine: LocalTranscription::ENGINE_PREFIX, outcome: "failed", error: "Local transcriber unavailable.")
      end
      TranscribeJob.perform_later(recording.id)
    end

    def hand_back(recording, dispatch, message)
      TranscribeJob.perform_later(recording.id) if recording.attempt_failed!(dispatch, message, permanent: false) == :requeued
    end

  end
end
