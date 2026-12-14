require "test_helper"
require "support/field_recording_helpers"

class FieldRecordingsControllerTest < ActionDispatch::IntegrationTest

  include FieldRecordingHelpers

  setup do
    @user = users(:user_1)
    @account = accounts(:personal_account)
    Setting.instance.update!(allow_agents: true)
    post login_path, params: { email_address: @user.email_address, password: "password123" }
  end

  test "declaring an upload returns a direct-upload URL and a pinned blob" do
    post account_field_recording_uploads_path(@account), params: {
      blob: { filename: "call.m4a", content_type: "audio/mp4", byte_size: 1234, checksum: "a" * 22 + "==" }
    }, as: :json

    assert_response :success
    body = response.parsed_body
    assert body["signed_id"].present?
    assert body.dig("direct_upload", "url").present?
    blob = ActiveStorage::Blob.find_signed(body["signed_id"])
    assert FieldRecording::Upload.pinned_to?(blob, account: @account, user: @user)
  end

  test "declaring a non-audio file is refused" do
    post account_field_recording_uploads_path(@account), params: {
      blob: { filename: "notes.txt", content_type: "text/plain", byte_size: 12, checksum: "a" * 22 + "==" }
    }, as: :json
    assert_response :unprocessable_entity
  end

  test "creating claims the upload and starts the probe" do
    blob = pinned_blob(account: @account, user: @user)

    assert_enqueued_with(job: FieldRecordings::ProbeJob) do
      post account_field_recordings_path(@account), params: {
        field_recording: { upload_id: blob.signed_id, title: "Board call", expected_speakers: 3 }
      }
    end
    recording = @account.field_recordings.last
    assert_equal "Board call", recording.title
    assert_equal 3, recording.expected_speakers
    assert_redirected_to account_field_path(@account, tab: "recordings", item: "recording-#{recording.to_param}")
  end

  test "creating with a recorded date keeps it, and an impossible one makes nothing" do
    blob = pinned_blob(account: @account, user: @user)
    post account_field_recordings_path(@account), params: {
      field_recording: { upload_id: blob.signed_id, title: "Old call", recorded_at: "2019-03-14" }
    }
    assert_equal Time.zone.local(2019, 3, 14), @account.field_recordings.last.recorded_at

    other = pinned_blob(account: @account, user: @user)
    assert_no_difference -> { FieldRecording.count } do
      post account_field_recordings_path(@account), params: {
        field_recording: { upload_id: other.signed_id, title: "Bad date", recorded_at: "2019-02-30" }
      }
    end
    assert_redirected_to account_field_path(@account, tab: "recordings")
  end

  test "editing changes when a recording was made, clears it, and refuses an impossible date" do
    recording = claimed_recording(account: @account, user: @user, title: "Call")

    patch account_field_recording_path(@account, recording), params: { field_recording: { recorded_at: "2019-03-14" } }
    assert_equal Time.zone.local(2019, 3, 14), recording.reload.recorded_at

    patch account_field_recording_path(@account, recording), params: { field_recording: { title: "Renamed" } }
    assert_equal Time.zone.local(2019, 3, 14), recording.reload.recorded_at, "no date sent, date kept"

    patch account_field_recording_path(@account, recording),
      params: { field_recording: { title: "Again", recorded_at: "2019-02-30" } }
    recording.reload
    assert_equal Time.zone.local(2019, 3, 14), recording.recorded_at
    assert_equal "Renamed", recording.title
    assert_match "recorded_at must be", flash[:alert]

    patch account_field_recording_path(@account, recording), params: { field_recording: { recorded_at: "" } }
    assert_nil recording.reload.recorded_at
  end

  test "a blob signed for something else can't become a recording" do
    message_blob = ActiveStorage::Blob.create_and_upload!(io: file_fixture("test_audio.mp3").open, filename: "voice.mp3")

    assert_no_difference -> { FieldRecording.count } do
      post account_field_recordings_path(@account), params: { field_recording: { upload_id: message_blob.signed_id } }
    end
    assert_redirected_to account_field_path(@account, tab: "recordings")
  end

  test "deleting discards and gives back unconsumed allowance" do
    recording = claimed_recording(account: @account, user: @user)
    recording.admit!(60_000)

    delete account_field_recording_path(@account, recording)
    assert recording.reload.discarded?
    assert_equal "released", recording.reservation.state
  end

  test "a discarded recording's audio is no longer served" do
    recording = claimed_recording(account: @account, user: @user)
    url = rails_blob_path(recording.audio, only_path: true)
    get url
    assert_response :redirect

    recording.discard_and_settle!
    get url
    assert_response :not_found
  end

  test "trying again makes a new recording from the same file" do
    recording = claimed_recording(account: @account, user: @user)
    recording.update_columns(status: "failed")

    assert_enqueued_with(job: FieldRecordings::ProbeJob) do
      post retry_account_field_recording_path(@account, recording)
    end
    again = @account.field_recordings.last
    assert_equal recording, again.retried_from
  end

  test "a site admin can re-transcribe a house transcript with Scribe, as a copy" do
    @user.update!(is_site_admin: true)
    recording = ready_recording(account: @account, user: @user)
    recording.update_columns(transcript_engine: "phonon-2.5-en")

    get account_field_recording_path(@account, recording)
    assert inertia_props.dig("props", "recording", "retranscribable")

    assert_enqueued_with(job: FieldRecordings::ProbeJob) do
      post retranscribe_account_field_recording_path(@account, recording)
    end
    copy = @account.field_recordings.order(:id).last
    assert_equal recording, copy.retried_from
    assert_equal "scribe", copy.transcribe_with
    assert recording.reload.ready?
  end

  test "re-transcribing with Scribe is for site admins only" do
    recording = ready_recording(account: @account, user: @user)
    recording.update_columns(transcript_engine: "phonon-2.5-en")

    get account_field_recording_path(@account, recording)
    assert_not inertia_props.dig("props", "recording", "retranscribable")

    assert_no_difference -> { FieldRecording.count } do
      post retranscribe_account_field_recording_path(@account, recording)
    end
    assert_response :not_found
  end

  test "a failed Scribe copy is not offered to try again, nor tried, for someone who isn't a site admin" do
    original = ready_recording(account: @account, user: @user)
    original.update_columns(transcript_engine: "phonon-2.5-en")
    copy = original.retranscribe_with_scribe!(by: users(:site_admin_user))
    copy.update_columns(status: "failed")

    get account_field_recording_path(@account, copy)
    assert_not inertia_props.dig("props", "recording", "retryable")

    assert_no_difference -> { FieldRecording.count } do
      post retry_account_field_recording_path(@account, copy)
    end

    @user.update!(is_site_admin: true)
    get account_field_recording_path(@account, copy)
    assert inertia_props.dig("props", "recording", "retryable")
  end

  test "a Scribe transcript has nothing to compare, so it isn't offered or copied" do
    @user.update!(is_site_admin: true)
    recording = ready_recording(account: @account, user: @user)

    get account_field_recording_path(@account, recording)
    assert_not inertia_props.dig("props", "recording", "retranscribable")

    assert_no_difference -> { FieldRecording.count } do
      post retranscribe_account_field_recording_path(@account, recording)
    end
    assert_redirected_to account_field_recording_path(@account, recording)
  end

  test "the transcript page plays the seekable copy of an MP3 once it exists, and asks for one until then" do
    blob = pinned_blob(account: @account, user: @user, fixture: "test_playback.mp3", content_type: "audio/mpeg")
    recording = FieldRecording::Upload.claim!(account: @account, user: @user, signed_id: blob.signed_id, attributes: {})
    recording.admit!(60_000)
    recording.accept_transcript!(recording.reload.claim_dispatch!, scribe_transcription)

    assert_enqueued_with(job: FieldRecordings::PlaybackJob, args: [ recording.id ]) do
      get account_field_recording_path(@account, recording)
    end
    assert_equal rails_blob_path(recording.audio, disposition: :inline), inertia_props.dig("props", "recording", "audio_url")

    recording.playback.attach(io: file_fixture("test_audio.webm").open, filename: "test_playback.m4a", content_type: "audio/mp4")
    @inertia_props = nil # the helper remembers the first response
    assert_no_enqueued_jobs(only: FieldRecordings::PlaybackJob) do
      get account_field_recording_path(@account, recording)
    end
    assert_equal rails_blob_path(recording.playback, disposition: :inline), inertia_props.dig("props", "recording", "audio_url")
  end

  test "the transcript page doesn't ask for a copy of a format the browser seeks well" do
    recording = ready_recording(account: @account, user: @user) # Opus in WebM
    assert_no_enqueued_jobs(only: FieldRecordings::PlaybackJob) do
      get account_field_recording_path(@account, recording)
    end
    assert_equal rails_blob_path(recording.audio, disposition: :inline), inertia_props.dig("props", "recording", "audio_url")
  end

  test "with a cache, a page opened again within the hour asks for one copy, and after the hour asks again" do
    blob = pinned_blob(account: @account, user: @user, fixture: "test_playback.mp3", content_type: "audio/mpeg")
    recording = FieldRecording::Upload.claim!(account: @account, user: @user, signed_id: blob.signed_id, attributes: {})
    recording.admit!(60_000)
    recording.accept_transcript!(recording.reload.claim_dispatch!, scribe_transcription)

    Rails.stub(:cache, ActiveSupport::Cache::MemoryStore.new) do
      assert_enqueued_jobs(1, only: FieldRecordings::PlaybackJob) do
        3.times { get account_field_recording_path(@account, recording) }
      end
      travel 61.minutes do
        assert_enqueued_jobs(1, only: FieldRecordings::PlaybackJob) do
          get account_field_recording_path(@account, recording)
        end
      end
    end
  end

  test "another account's recording is not found" do
    other = claimed_recording(account: accounts(:another_team), user: @user)
    delete account_field_recording_path(@account, other)
    assert_response :not_found
    assert other.reload.kept?
  end

  test "the Field page lists recordings and the allowance" do
    recording = claimed_recording(account: @account, user: @user, title: "Board call")
    recording.admit!(30.minutes.in_milliseconds)

    get account_field_path(@account, tab: "recordings")
    assert_response :success
    props = inertia_props["props"]
    assert_equal "recordings", props["tab"]
    assert_equal [ "Board call" ], props["items"].map { |r| r["title"] }
    assert_equal 30.minutes.in_milliseconds, props["recording_allowance"]["used_ms"]
    assert_equal 5.hours.in_milliseconds, props["recording_allowance"]["limit_ms"], "Companions' hours"
    assert_equal 30, props["recording_allowance"]["window_days"]
  end

  test "the transcript page gets a supplied transcript's turns, and no timed words" do
    recording = FieldRecording::Upload.claim!(
      account: @account, user: @user, signed_id: pinned_blob(account: @account, user: @user).signed_id,
      attributes: { title: "Archive", recorded_at: Time.utc(2026, 4, 7), source_path: "media/a.md" },
      supplied_turns: FieldRecording::SuppliedTranscript.parse("Anna: Hi.\nDaniel: Hello.\nAnna: Bye.")
    )
    get account_field_recording_path(@account, recording)
    props = inertia_props["props"]
    assert_equal [ "supplied", [], %w[Anna Daniel Anna] ],
      [ props.dig("recording", "transcript_source"), props.dig("transcript", "words"),
        props.dig("recording", "turns").map { |turn| turn["spk"] } ]
    assert_equal "media/a.md", props.dig("recording", "source_path")
    assert_equal [ nil, nil ], props["speakers"].map { |speaker| speaker["talk_ms"] }
  end

  test "a recording's notes are written on the transcript page, shown there and in the viewer, not in the grid" do
    recording = ready_recording(account: @account, user: @user, title: "Board call")
    show = account_field_recording_path(@account, recording)

    patch show, params: { field_recording: { notes: "## Actions\n\n- Call Bob" } }, headers: { "Referer" => show }
    assert_redirected_to show
    assert_equal "## Actions\n\n- Call Bob", recording.reload.notes

    get show
    assert_equal "## Actions\n\n- Call Bob", inertia_props.dig("props", "recording", "notes")

    get account_field_path(@account, tab: "recordings", item: "recording-#{recording.to_param}")
    @inertia_props = nil # memoized per test
    props = inertia_props["props"]
    assert_equal "## Actions\n\n- Call Bob", props.dig("current_item", "notes")
    assert_equal [ [ nil, true ] ], props["items"].map { |item| [ item["notes"], item["has_notes"] ] }

    patch show, params: { field_recording: { notes: "x" * (FieldRecording::MAX_NOTES_LENGTH + 1) } }, headers: { "Referer" => show }
    assert_redirected_to show
    assert_equal "## Actions\n\n- Call Bob", recording.reload.notes, "too long leaves the notes as they were"

    patch show, params: { field_recording: { notes: "  \n" } }, headers: { "Referer" => show }
    assert_nil recording.reload.notes
  end

  test "a line of the transcript can be corrected" do
    recording = ready_recording(account: @account, user: @user)

    patch line_account_field_recording_path(@account, recording),
      params: { line: { first: 1, last: 1, text: "Dan", was: "there", revision: recording.transcript_revision } }

    assert_redirected_to account_field_recording_path(@account, recording)
    recording.reload
    assert_equal %w[hello Dan], recording.transcript_words.reject { |word| word["k"] == "s" }.map { |word| word["t"] }
    assert_includes recording.transcript_text, "Dan"
    assert_equal [ 2000, 2600 ], recording.transcript_words.last.values_at("s", "e")
  end

  test "a line can be given to another speaker on the page" do
    recording = ready_recording(account: @account, user: @user)
    anna = recording.speakers.find_by!(label: "speaker_0")
    anna.name_as!(@account.field_voices.create!(name: "Anna"), by: @user)
    recording.reload

    patch line_speaker_account_field_recording_path(@account, recording),
      params: { line: { first: 1, last: 1, was: "there", revision: recording.transcript_revision, speaker: anna.to_param } }

    assert_redirected_to account_field_recording_path(@account, recording)
    recording.reload
    assert_equal %w[speaker_0 speaker_0], recording.transcript_words.reject { |word| word["k"] == "s" }.map { |word| word["spk"] }
    assert_equal [ "Anna" ], recording.speakers.active.map(&:display_name)
    assert recording.speakers.find_by!(label: "speaker_1").retired?
    assert_match(/Anna: hello\n\[00:02\] Anna: there|Anna: hello there/, recording.transcript_text)
  end

  test "a line can be given to someone new, and a stale or unknown choice changes nothing" do
    recording = ready_recording(account: @account, user: @user)

    patch line_speaker_account_field_recording_path(@account, recording),
      params: { line: { first: 0, last: 0, was: "hello", revision: recording.transcript_revision, speaker: "new" } }
    recording.reload
    assert_equal %w[speaker_1 speaker_2], recording.speakers.active.in_order.map(&:label)
    assert_equal [ "Speaker 2", "Speaker 3" ], recording.speakers.active.in_order.map(&:display_name), "nobody is renumbered"
    assert recording.speakers.find_by!(label: "speaker_0").retired?
    seen = recording.transcript_revision

    [ { speaker: "new", was: "hello", revision: "0000000000000000" },
      { speaker: "new", was: "goodbye", revision: seen },
      { speaker: "nobody", was: "hello", revision: seen } ].each do |line|
      patch line_speaker_account_field_recording_path(@account, recording), params: { line: { first: 0, last: 0, **line } }
      follow_redirect!
      assert inertia_props.dig("props", "errors", "line_speaker").present?, line.inspect
    end
    assert_equal seen, recording.reload.transcript_revision
  end

  test "another account's line can't be given to anyone" do
    recording = ready_recording(account: accounts(:another_team), user: @user)

    patch line_speaker_account_field_recording_path(@account, recording),
      params: { line: { first: 1, last: 1, was: "there", revision: recording.transcript_revision, speaker: "new" } }

    assert_response :not_found
    assert_equal %w[speaker_0 speaker_1], recording.reload.speakers.map(&:label).sort
  end

  test "retired speakers are absent from the page and direct naming or unname requests are refused" do
    recording = ready_recording(account: @account, user: @user)
    active, retired = recording.speakers.to_a
    retired.name_as!(@account.field_voices.create!(name: "Retained identity"), by: @user)
    recording.reload.reassign_line!({ first: 1, last: 1 }, to: active, was: "there",
      revision: recording.transcript_revision)
    assert retired.reload.retired?
    before = retired.attributes

    get account_field_recording_path(@account, recording)
    assert_response :success
    assert_equal [ active.to_param ], inertia_props.dig("props", "speakers").map { |speaker| speaker["id"] }

    [ { name: "Replacement identity" }, { unname: true } ].each do |attributes|
      assert_no_difference -> { FieldVoice.count } do
        patch account_field_recording_speaker_path(@account, recording, retired), params: { speaker: attributes }
        assert_response :not_found
      end
      assert_equal before, retired.reload.attributes, "a rejected action must preserve the retained naming and provenance"
    end
  end

  test "a correction to a line that changed meanwhile is refused" do
    recording = ready_recording(account: @account, user: @user)

    patch line_account_field_recording_path(@account, recording),
      params: { line: { first: 1, last: 1, text: "Dan", was: "where", revision: recording.transcript_revision } }

    assert_redirected_to account_field_recording_path(@account, recording)
    follow_redirect!
    assert_match "changed", inertia_props.dig("props", "errors", "line")
    assert_equal %w[hello there], recording.reload.transcript_words.reject { |word| word["k"] == "s" }.map { |word| word["t"] }
  end

  test "a supplied transcript's line can be corrected" do
    recording = FieldRecording::Upload.claim!(
      account: @account, user: @user, signed_id: pinned_blob(account: @account, user: @user).signed_id,
      attributes: { title: "Archive" },
      supplied_turns: FieldRecording::SuppliedTranscript.parse("Anna: Hi Dad.\nDaniel: Hello.\nAnna: Bye.")
    )

    patch line_account_field_recording_path(@account, recording),
      params: { line: { index: 0, text: "Hi Dan.", was: "Hi Dad.", revision: recording.transcript_revision } }

    recording.reload
    assert_equal "Hi Dan.", recording.transcript_turns.first["t"]
    assert_includes recording.transcript_text, "Hi Dan."
  end

  test "another account's recording can't be corrected" do
    recording = ready_recording(account: accounts(:another_team), user: @user)

    patch line_account_field_recording_path(@account, recording),
      params: { line: { first: 1, last: 1, text: "Dan", was: "there", revision: recording.transcript_revision } }

    assert_response :not_found
    assert_equal %w[hello there], recording.reload.transcript_words.reject { |word| word["k"] == "s" }.map { |word| word["t"] }
  end

  test "a correction made against an older transcript is refused, even where the text still matches" do
    recording = ready_recording(account: @account, user: @user)
    words = recording.transcript_words
    # Three lines: "A B" (speaker_0), "Yes" (speaker_1), "Yes" (speaker_2).
    recording.update!(transcript_words: [
      words[0].merge("t" => "A", "s" => 0, "e" => 100, "spk" => "speaker_0"),
      { "s" => 100, "e" => 100, "t" => " ", "k" => "s", "spk" => "speaker_0" },
      words[0].merge("t" => "B", "s" => 150, "e" => 250, "spk" => "speaker_0"),
      words[0].merge("t" => "Yes", "s" => 3000, "e" => 3200, "spk" => "speaker_1"),
      words[0].merge("t" => "Yes", "s" => 6000, "e" => 6200, "spk" => "speaker_2")
    ])
    seen = recording.transcript_revision

    # Someone else removes "B": every later line moves down one word.
    recording.correct_line!({ first: 0, last: 1 }, text: "A", was: "A B", revision: seen)

    # The edit made earlier for speaker_1's "Yes" (positions 2..2) would now hit speaker_2's.
    patch line_account_field_recording_path(@account, recording),
      params: { line: { first: 2, last: 2, text: "No", was: "Yes", revision: seen } }

    spoken = recording.reload.transcript_words.reject { |word| word["k"] == "s" }
    assert_equal [ %w[A speaker_0], %w[Yes speaker_1], %w[Yes speaker_2] ], spoken.map { |w| w.values_at("t", "spk") }
  end

  test "the summary can be written again" do
    recording = ready_recording(account: @account, user: @user)
    recording.update_columns(summary_long: "Old.", summarized_at: 1.hour.ago)
    with_house_summaries do
      assert_enqueued_with(job: FieldItems::SummarizeJob) do
        post resummarize_account_field_recording_path(@account, recording)
      end
    end
    assert_response :redirect
    assert_nil recording.reload.summarized_at
  end

  test "asking again while a summary is being written says so and queues nothing" do
    recording = ready_recording(account: @account, user: @user)
    recording.update_columns(summary_long: "Old.", summarized_at: nil, summary_claimed_at: 1.minute.ago)
    with_house_summaries do
      assert_no_enqueued_jobs(only: FieldItems::SummarizeJob) do
        post resummarize_account_field_recording_path(@account, recording)
      end
    end
    follow_redirect!
    assert_equal "A summary is already being written.", inertia_props.dig("props", "errors", "summary")
  end

  test "another account's recording can't be resummarised" do
    recording = ready_recording(account: accounts(:another_team), user: @user)
    with_house_summaries { post resummarize_account_field_recording_path(@account, recording) }
    assert_response :not_found
  end

  private

  def with_house_summaries
    previous = ENV["HOUSE_INFERENCE_OPENROUTER_API_KEY"]
    ENV["HOUSE_INFERENCE_OPENROUTER_API_KEY"] = "test-key"
    FieldSummaries.live = true
    yield
  ensure
    ENV["HOUSE_INFERENCE_OPENROUTER_API_KEY"] = previous
    FieldSummaries.live = false
  end


  test "looking for known voices again queues the pass and returns to the transcript" do
    recording = long_ready_recording(account: @account, user: @user)
    with_recognition(@account) do
      assert_enqueued_with(job: FieldRecordings::IdentifyJob, args: [ recording.id ]) do
        post identify_again_account_field_recording_path(@account, recording)
      end
    end
    assert_redirected_to account_field_recording_path(@account, recording)
    assert_match "Looking again", flash[:notice]
    assert_match "No voice is checked enough to guess with confidence yet", flash[:notice], "no print has passed its check in this fixture"

    post identify_again_account_field_recording_path(@account, recording)
    assert_equal "Nothing to look for again here.", flash[:notice], "recognition off: nothing queued, and it says so"
  end

  test "looking again names the voices checked enough to guess with confidence, and says others can hint" do
    recording = long_ready_recording(account: @account, user: @user)
    prints = %w[Peter Daniel].map { |name| Struct.new(:field_voice).new(Struct.new(:name).new(name)) }
    with_recognition(@account) do
      FieldVoiceprints::Identification.stub :active_prints, prints do
        post identify_again_account_field_recording_path(@account, recording)
      end
    end
    assert_match "Only Daniel and Peter are checked enough to guess with confidence; other voices this Field knows can show as \"maybe\" hints.", flash[:notice]
    assert_match "Speakers someone has named keep their names; a guess nobody has confirmed yet can change.", flash[:notice]
  end

  test "another account's recording can't be looked at again" do
    other = long_ready_recording(account: accounts(:another_team), user: @user)
    post identify_again_account_field_recording_path(@account, other)
    assert_response :not_found
  end

end
