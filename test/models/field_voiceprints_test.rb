require "test_helper"
require "support/field_recording_helpers"

class FieldVoiceprintsTest < ActiveSupport::TestCase

  include ActiveJob::TestHelper

  include FieldRecordingHelpers

  setup do
    @account = accounts(:personal_account)
    @user = users(:user_1)
    @recording = long_ready_recording(account: @account, user: @user)
    @speaker, @other = @recording.speakers.to_a
    @voice = @account.field_voices.create!(name: "Tomás")
    @speaker.name_as!(@voice, by: @user)
  end

  def fake_cut(&)
    FieldVoiceprints::Sample.stub(:cut, ->(_recording, _segments, &block) {
      Tempfile.create([ "s", ".wav" ]) { |file| block.call(file.path) }
    }, &)
  end

  def embeddings(vector = voice_vector(1)) = FakeVoiceEmbeddings.new({ default: vector })

  # A client whose embed runs `during` first: something a person does while
  # the audio work is outside every lock.
  def embeddings_while(vector = voice_vector(1), &during)
    client = Object.new
    client.define_singleton_method(:embed) do |_wav|
      during.call
      FieldVoiceprints::VoiceEmbeddings::Result.new(embedding: vector, profile: FieldVoiceprints::Profiles::ECAPA)
    end
    client
  end

  def snapshot(speaker = @speaker) = FieldVoiceprints::Learning.snapshot_for(speaker.reload)

  test "both gates must be open, and the house gate is the voice service being configured" do
    assert @account.recognise_voices?, "recognition is on by default"
    assert_not FieldVoiceprints.house_enabled?, "no voice service is configured here"
    assert_not FieldVoiceprints.enabled_for?(@account)
    with_recognition(@account) { assert FieldVoiceprints.enabled_for?(@account) }
    with_recognition(@account) do
      @account.update!(recognise_voices: false)
      assert_not FieldVoiceprints.enabled_for?(@account)
    end

    with_recognition(@account) do
      ENV["VOICE_EMBEDDING_TOKEN"] = "short"
      assert_not FieldVoiceprints.house_enabled?, "a service without a real token is not configured"
    end
  end

  test "the sample is clean turns only, at least 4 s, at most 30 s" do
    segments = FieldVoiceprints::Sample.segments_for(@speaker)
    assert_equal [ [ 0, 12_000 ], [ 17_000, 22_000 ] ], segments, "the first two words are one turn"

    error = assert_raises(FieldVoiceprints::Sample::Refused) { FieldVoiceprints::Sample.segments_for(@other) }
    assert_match "isn't enough clear speech", error.message
  end

  # speaker_0 of a recording with these words.
  def speaker_saying(*spoken)
    recording = queued_recording(account: @account, user: @user)
    recording.accept_transcript!(recording.claim_dispatch!, scribe_transcription(words: scribe_words(*spoken)))
    recording.reload.speakers.find { |each| each.label == "speaker_0" }
  end

  test "a long speaker is cut to 30 s, longest turn first, played back in the order it was said" do
    speaker = speaker_saying(
      [ "speaker_0", 0.0, 20.0, "long" ], [ "speaker_1", 22.0, 23.0, "reply" ],
      [ "speaker_0", 25.0, 50.0, "longer" ], [ "speaker_1", 52.0, 53.0, "reply" ],
      [ "speaker_0", 55.0, 65.0, "short" ]
    )
    assert_equal [ [ 0, 5_000 ], [ 25_000, 50_000 ] ], FieldVoiceprints::Sample.segments_for(speaker),
      "5 s of the 20 s turn, and all of the 25 s one"
  end

  test "a turn with somebody else within a second of it isn't used, and four clean seconds are enough" do
    clean = [ "speaker_0", 20.0, 24.0, "clean" ]
    near = [ [ "speaker_0", 0.0, 10.0, "crowded" ], [ "speaker_1", 10.9, 12.0, "reply" ] ]
    assert_equal [ [ 20_000, 24_000 ] ], FieldVoiceprints::Sample.segments_for(speaker_saying(*near, clean))

    clean[2] = 23.999
    assert_raises(FieldVoiceprints::Sample::Refused) { FieldVoiceprints::Sample.segments_for(speaker_saying(*near, clean)) }
  end

  test "fewer speakers than expected means no sample" do
    @recording.update_columns(expected_speakers: 3)
    error = assert_raises(FieldVoiceprints::Sample::Refused) { FieldVoiceprints::Sample.segments_for(@speaker.reload) }
    assert_match "Fewer voices", error.message
  end

  test "the sample is really cut by ffmpeg, as the mono 16 kHz WAV the voice service takes" do
    recording = ready_recording(account: @account, user: @user)
    FieldVoiceprints::Sample.cut(recording, [ [ 0, 400 ], [ 500, 900 ] ]) do |path|
      assert_operator File.size(path), :>, 1000
      assert_equal [ "RIFF", "WAVE", 1, 16_000 ], File.binread(path, 28).unpack("a4x4a4x10vV")
      assert_operator FieldRecording::Probe.duration_ms(path), :<=, 1_000
    end
  end

  test "one pass cuts several samples, each byte for byte what a single cut makes" do
    recording = ready_recording(account: @account, user: @user)
    lists = [ [ [ 0, 400 ], [ 500, 900 ] ], [ [ 100, 300 ] ], [ [ 200, 700 ] ] ]
    singles = lists.map { |segments| FieldVoiceprints::Sample.cut(recording, segments) { |path| File.binread(path) } }
    opened = 0
    blob = recording.audio.blob
    original = blob.method(:open)
    blob.define_singleton_method(:open) { |*args, **options, &block| opened += 1; original.call(*args, **options, &block) }
    many = FieldVoiceprints::Sample.cut_many(recording, lists) { |paths| paths.map { |path| File.binread(path) } }
    assert_equal 1, opened, "the recording is fetched once for all of them"
    assert_equal singles, many
  end

  test "nothing biometric happens while a gate is shut: nothing learned, nothing embedded, no guess" do
    client = embeddings
    store_print!(@voice)
    before = FieldVoiceSample.count
    assert_nil snapshot, "a naming with the gate shut queues no learning"
    assert_nil FieldVoiceprints::Identification.run!(untouched_recording, client:)
    assert_empty client.calls
    assert_equal before, FieldVoiceSample.count
  end

  test "forget is always allowed, with no gate or print, moves the generations on and stops learning" do
    store_print!(@voice)
    before = @voice.reload.print_generation
    learning = @voice.learning_generation
    @other.update!(recognised_voice: @voice, recognition_confidence: 80, recognition_print_generation: before)

    @voice.forget! # gates are shut here
    assert_nil FieldVoiceprint.find_by(field_voice: @voice)
    assert_operator @voice.reload.print_generation, :>, before
    assert_operator @voice.learning_generation, :>, learning
    assert_not @voice.remember?
    assert_nil @other.reload.recognised_voice_id
    assert_equal "Tomás", @speaker.reload.display_name, "names people gave stay"

    assert_nothing_raised { accounts(:another_team).field_voices.create!(name: "No print").forget! }
  end

  test "a sample learned after a gate shut, or after the learning generation moved, is thrown away" do
    client = embeddings
    taken = with_recognition(@account) { snapshot }
    assert_equal :stale, fake_cut { FieldVoiceprints::Learning.learn!(taken, client:) }, "gate shut mid-flight"

    with_recognition(@account) do
      taken = snapshot
      @voice.update_columns(learning_generation: @voice.reload.learning_generation + 1) # someone else's change landed
      assert_equal :stale, fake_cut { FieldVoiceprints::Learning.learn!(taken, client:) }
    end
    assert_empty client.calls
    assert_nil @voice.reload.voiceprint
    assert_equal 0, FieldVoiceSample.count
  end

  def fill_with_included!(voice, count: FieldVoiceprints::Limits::ACTIVE)
    (count / 2.0).ceil.times.flat_map { long_ready_recording(account: @account, user: @user).speakers.to_a }.first(count).map do |speaker|
      speaker.name_as!(voice, by: @user)
      digest = FieldVoiceSample.source_digest_for(speaker.reload, [ [ 0, 12_000 ] ])
      sample = voice.samples.create!(account: @account, field_recording_speaker: speaker, field_recording_id: speaker.field_recording_id,
        speech_ms: 17_000, profile: FieldVoiceprints::Profiles::ECAPA, label_origin: "human", eligible: true,
        source_segments: [ [ 0, 12_000 ] ], source_digest: digest, vector: voice_vector(1))
      speaker.update!(sample_confirmed_digest: digest, sample_confirmed_by: @user, sample_confirmed_at: Time.current)
      assert sample.manually_confirmed?, "a confirmed, included sample: none of them is awaiting review"
      sample
    end
  end

  test "with twenty included, no new candidate is offered, but an included one can still be refreshed" do
    included = fill_with_included!(@voice)
    with_recognition(@account) do
      assert FieldVoiceprints::Limits.full?(@voice)
      assert_not FieldVoiceprints::Learning.enqueue!(snapshot), "a new candidate is not queued"
      assert_nil @speaker.reload.sample_learning_status

      assert_equal :no_sample, fake_cut { FieldVoiceprints::Learning.learn!(snapshot, client: embeddings) },
        "one already queued before the twentieth is dropped, not offered"
      assert_nil FieldVoiceSample.find_by(field_voice: @voice, field_recording_speaker: @speaker)

      refreshed = included.first.field_recording_speaker
      assert_not FieldVoiceprints::Limits.full?(@voice, speaker: refreshed)
      included.first.update!(eligible: false) # rejected
      assert_not FieldVoiceprints::Limits.full?(@voice), "below twenty, candidates are offered again"
      assert FieldVoiceprints::Learning.enqueue!(snapshot)
    end
  end

  # A recording nobody has touched: identification may guess at its speakers.
  def untouched_recording = long_ready_recording(account: @account, user: @user)

  def identify!(recording, client = embeddings)
    with_recognition(@account) { fake_cut { FieldVoiceprints::Identification.run!(recording, client:) } }
  end

  test "identification matches only current, active prints, then guesses at an untouched speaker" do
    store_print!(@voice, vector: voice_vector(1))
    stale = @account.field_voices.create!(name: "Stale")
    store_print!(stale, vector: voice_vector(1)).update_columns(generation: 0) # no longer current
    unchecked = @account.field_voices.create!(name: "Unchecked")
    store_print!(unchecked, vector: voice_vector(1), active: false) # not validated yet
    fresh = untouched_recording

    assert_equal 1, identify!(fresh), "the matching stale and unchecked prints would have tied it"

    speaker = fresh.speakers.first.reload
    assert_equal @voice, speaker.recognised_voice
    assert_equal 100, speaker.recognition_confidence
    assert_equal 0, speaker.recognition_decision_generation
    assert speaker.probe_embedding.present?, "the probe is kept for matching again"
    assert_equal "Speaker 1", speaker.display_name, "a recognition is a guess, not a name"
    assert_nil fresh.speakers.last.reload.recognised_voice_id, "too little clean speech to embed"
  end

  test "a late match honours what a person decided meanwhile: named, then un-named" do
    store_print!(@voice)
    fresh = untouched_recording
    speaker = fresh.speakers.first
    client = embeddings_while(voice_vector(@voice.id % 100)) do
      speaker.name_as!(@account.field_voices.create!(name: "Someone"), by: @user)
      speaker.reload.unname!
    end
    identify!(fresh, client)
    assert_nil speaker.reload.recognised_voice_id, "a correction back to 'Speaker 1' is respected"
  end

  # A guess as Identification writes it: stamped with the live cohort key.
  def guess!(speaker, generation: @voice.reload.print_generation)
    speaker.update!(recognised_voice: @voice, recognition_confidence: 80, recognition_print_generation: generation,
      recognition_decision_generation: speaker.decision_generation,
      recognition_cohort: FieldVoiceprints::Cohort.active(@account).last)
    speaker.reload.recognition_token
  end

  test "a stale chip can't confirm or dismiss: different guess, decision since, print moved, gate shut" do
    store_print!(@voice)
    speaker = untouched_recording.speakers.first
    old_token = guess!(speaker)
    other = @account.field_voices.create!(name: "Priya")
    store_print!(other)
    speaker.update!(recognised_voice: other, recognition_print_generation: other.reload.print_generation)

    with_recognition(@account) do
      assert_not speaker.confirm_recognition!(by: @user, shown: old_token), "the chip showed Tomás, the guess is now Priya"
      assert_not speaker.dismiss_recognition!(shown: old_token)
    end
    assert_equal other, speaker.reload.recognised_voice, "a refused stale request changes nothing"

    token = guess!(speaker, generation: @voice.reload.print_generation - 1) # print replaced since
    with_recognition(@account) { assert_not speaker.confirm_recognition!(by: @user, shown: token) }
    assert_nil speaker.reload.field_voice

    token = guess!(speaker)
    speaker.update!(decision_generation: speaker.decision_generation + 1) # decided on since, the guess still there
    with_recognition(@account) { assert_not speaker.confirm_recognition!(by: @user, shown: token) }
    assert_not speaker.dismiss_recognition!(shown: token)

    token = guess!(speaker)
    assert_not speaker.confirm_recognition!(by: @user, shown: token), "gate shut"
    assert speaker.dismiss_recognition!(shown: token), "dismissing a guess works with the gate shut"
    assert_nil speaker.reload.recognised_voice_id
  end

  test "un-naming or discarding between the naming and the embedding stops the embedding" do
    client = embeddings
    with_recognition(@account) do
      taken = snapshot
      @speaker.reload.unname!
      @speaker.reload.name_as!(@voice, by: @user) # same voice again, but a new decision
      assert_equal :stale, fake_cut { FieldVoiceprints::Learning.learn!(taken, client:) }

      taken = snapshot
      @recording.discard_and_settle!
      assert_equal :stale, fake_cut { FieldVoiceprints::Learning.learn!(taken, client:) }
    end
    assert_empty client.calls
    assert_equal 0, FieldVoiceSample.count
  end

  test "switching the gate on builds nothing by itself for voices named before" do
    with_recognition(@account) do
      @account.update!(recognise_voices: false)
      assert_no_enqueued_jobs(only: FieldVoices::LearnSampleJob) { @account.update!(recognise_voices: true) }
      assert_equal 0, FieldVoiceprint.count + FieldVoiceSample.count
    end
  end

  test "prints refuse to be serialised" do
    print = store_print!(@voice)
    assert_raises(NotImplementedError) { print.as_json }
    assert_no_match print.print, print.inspect
  end

  test "the restore reset clears every print, sample, guess, kept embedding and listening receipt, keeps names, and moves every generation" do
    with_recognition(@account) { fake_cut { FieldVoiceprints::Learning.learn!(snapshot, client: embeddings) } }
    assert_equal 1, FieldVoiceSample.count
    @other.update!(recognised_voice: @voice, recognition_print_generation: 1, recognition_decision_generation: 0)
    @other.update!(probe_embedding: "[1]", probe_profile: "ecapa-test")
    @speaker.reload.update!(sample_confirmed_digest: "heard", sample_confirmed_by: @user, sample_confirmed_at: Time.current)
    before = @voice.reload.print_generation
    learning = @voice.learning_generation
    probes = @account.reload.field_probe_generation

    FieldVoiceprints.reset_all!
    assert_equal 0, FieldVoiceprint.count
    assert_equal 0, FieldVoiceSample.count
    assert_nil @other.reload.recognised_voice_id
    assert_nil @other.probe_embedding
    assert_operator @account.reload.field_probe_generation, :>, probes, "an embedding under way now is not kept"
    assert_operator @voice.reload.print_generation, :>, before
    assert_operator @voice.learning_generation, :>, learning
    assert_equal "Tomás", @speaker.reload.display_name
    assert_equal [ nil, nil, nil, nil ],
      [ @speaker.sample_learning_status, @speaker.sample_confirmed_digest, @speaker.sample_confirmed_by_id, @speaker.sample_confirmed_at ]
  end

  test "deleting a voice forgets its print and returns its speakers to 'Speaker N'" do
    store_print!(@voice)
    @voice.delete_identity!
    assert_nil FieldVoiceprint.find_by(field_voice_id: @voice.id)
    assert_equal "Speaker 1", @speaker.reload.display_name
    assert @voice.reload.discarded?
    assert_match "Speaker 1:", @recording.reload.transcript_text
  end

  test "a pass that finds nothing clears a guess made with a print that's since been replaced" do
    store_print!(@voice)
    fresh = untouched_recording
    identify!(fresh, embeddings(voice_vector(@voice.id % 100)))
    speaker = fresh.speakers.first.reload
    assert_equal @voice, speaker.recognised_voice

    # Learned again from other samples: same voice, a newer print that no
    # longer sounds like this speaker.
    generation = @voice.reload.print_generation + 1
    @voice.update_columns(print_generation: generation)
    FieldVoiceprint.find_by!(field_voice: @voice).update!(generation:, print: JSON.generate(voice_vector(150)))
    restamp_cohort!(@account) # as the check would, once it has run on the new print
    assert_equal 0, identify!(fresh)
    assert_nil speaker.reload.recognised_voice_id
  end

end
