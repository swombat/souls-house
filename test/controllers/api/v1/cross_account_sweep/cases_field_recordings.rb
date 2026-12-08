require "support/field_recording_helpers"

# Field recordings that take an id: the recording, its audio and lines, a
# line correction, a retry, its speakers and its tags.
module ApiV1CrossAccountSweep

  # FieldRecordingHelpers outside a test instance: it only needs file_fixture.
  class RecordingMaker

    include FieldRecordingHelpers

    def file_fixture(name) = Rails.root.join("test/fixtures/files", name)

  end

  # Transcribed, with two speakers (speaker_0 says "hello").
  def self.sweep_recording(side)
    residents_on!
    RecordingMaker.new.ready_recording(account: side.account, user: side.user, title: "Sweep")
  end

  sweep "GET /api/v1/field/recordings/:id" do |side, _kind|
    { path: "/api/v1/field/recordings/#{sweep_recording(side).to_param}" }
  end

  sweep "GET /api/v1/field/recordings/:id/audio", own: :found do |side, _kind|
    { path: "/api/v1/field/recordings/#{sweep_recording(side).to_param}/audio" }
  end

  sweep "GET /api/v1/field/recordings/:id/lines" do |side, _kind|
    { path: "/api/v1/field/recordings/#{sweep_recording(side).to_param}/lines" }
  end

  sweep "PATCH /api/v1/field/recordings/:id/lines/:line" do |side, _kind|
    recording = sweep_recording(side)
    first = recording.transcript_lines.first
    { path: "/api/v1/field/recordings/#{recording.to_param}/lines/#{first[:line]}",
      params: { text: "hullo", was: first[:text], revision: recording.transcript_revision },
      effect: -> { recording.reload.transcript_lines.first[:text] == "hullo" } }
  end

  # Editing, deleting and retrying a recording are a person's acts
  # (RecordingsController::HUMAN_ACTIONS, require_human_actor!).
  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/field/recordings/:id", keys: :human, refused: { resident: :forbidden } do |side, _kind|
      recording = sweep_recording(side)
      { path: "/api/v1/field/recordings/#{recording.to_param}", params: { title: "Swept" },
        effect: -> { recording.reload.title == "Swept" } }
    end
  end

  sweep "DELETE /api/v1/field/recordings/:id", keys: :human, own: :no_content, refused: { resident: :forbidden } do |side, _kind|
    recording = sweep_recording(side)
    { path: "/api/v1/field/recordings/#{recording.to_param}", effect: -> { recording.reload.discarded? } }
  end

  # Only a failed or rejected recording can be tried again.
  sweep "POST /api/v1/field/recordings/:id/retry", keys: :human, own: :created, refused: { resident: :forbidden } do |side, _kind|
    recording = sweep_recording(side)
    recording.update_columns(status: "failed")
    { path: "/api/v1/field/recordings/#{recording.to_param}/retry",
      effect: -> { FieldRecording.where(retried_from: recording).exists? } }
  end

  # Deciding who a speaker is, is a person's act (SpeakersController).
  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/field/recordings/:recording_id/speakers/:id", keys: :human, refused: { resident: :forbidden } do |side, _kind|
      recording = sweep_recording(side)
      speaker = recording.speakers.active.first
      { path: "/api/v1/field/recordings/#{recording.to_param}/speakers/#{speaker.to_param}",
        params: { ignore: true, ignore_as: "noise" }, effect: -> { speaker.reload.ignored? } }
    end
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/field/recordings/:recording_id/tags" do |side, _kind|
      recording = sweep_recording(side)
      { path: "/api/v1/field/recordings/#{recording.to_param}/tags", params: { add: [ "swept" ] },
        effect: -> { recording.tag_names.include?("swept") } }
    end
  end

  # A voice is who someone is across recordings: naming, deleting, forgetting
  # and remembering one are a person's acts (VoicesController,
  # require_human_actor! except index and resolve).
  def self.sweep_voice(side, remember: true)
    residents_on!
    side.account.field_voices.create!(name: "Sweep Voice", remember:)
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/field/voices/:id", keys: :human, refused: { resident: :forbidden } do |side, _kind|
      voice = sweep_voice(side)
      { path: "/api/v1/field/voices/#{voice.to_param}", params: { name: "Swept Voice" },
        effect: -> { voice.reload.name == "Swept Voice" } }
    end
  end

  sweep "DELETE /api/v1/field/voices/:id", keys: :human, own: :no_content, refused: { resident: :forbidden } do |side, _kind|
    voice = sweep_voice(side)
    { path: "/api/v1/field/voices/#{voice.to_param}", effect: -> { !FieldVoice.kept.exists?(voice.id) } }
  end

  # Starts from a stored print and an uploaded sample, so the effect is that
  # both are gone, not only that learning was switched off (Mira, #1267).
  sweep "DELETE /api/v1/field/voices/:id/print", keys: :human, own: :no_content, refused: { resident: :forbidden } do |side, _kind|
    sample = sweep_sample(side)
    voice = sample.field_voice
    print = FieldVoiceprint.create!(account: side.account, field_voice: voice, generation: voice.print_generation,
      print: "sweep-not-a-biometric-print", profile: "ecapa-sweep", sample_digest: "sweep",
      sample_count: 1, recording_count: 0, speech_ms: 4_000)
    { path: "/api/v1/field/voices/#{voice.to_param}/print",
      effect: -> { !FieldVoiceprint.exists?(print.id) && !FieldVoiceSample.exists?(sample.id) && !voice.reload.remember } }
  end

  sweep "POST /api/v1/field/voices/:id/remember", keys: :human, own: :no_content, refused: { resident: :forbidden } do |side, _kind|
    voice = sweep_voice(side, remember: false)
    { path: "/api/v1/field/voices/#{voice.to_param}/remember", effect: -> { voice.reload.remember } }
  end

end
