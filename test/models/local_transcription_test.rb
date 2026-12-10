require "test_helper"
require "webmock/minitest"

class LocalTranscriptionTest < ActiveSupport::TestCase

  TOKEN = "t" * 32
  BASE = "http://souls-house-local-transcription:8080"
  KEYS = %w[LOCAL_TRANSCRIPTION_URL LOCAL_TRANSCRIPTION_TOKEN].freeze

  setup do
    @previous = KEYS.index_with { |key| ENV[key] }
    @audio = Tempfile.new([ "call", ".m4a" ]).tap { |file| file.write("audio"); file.flush }
  end

  teardown do
    @previous.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    @audio.close!
  end

  def configure(url = BASE, token = TOKEN)
    ENV["LOCAL_TRANSCRIPTION_URL"] = url
    ENV["LOCAL_TRANSCRIPTION_TOKEN"] = token
  end

  def transcribe = LocalTranscription.transcribe(@audio.path, duration_ms: 60_000, hotwords: [ "Lume" ])

  def word(text, start, finish, speaker = "speaker_0")
    { "type" => "word", "text" => text, "start" => start, "end" => finish, "speaker_id" => speaker }
  end

  test "unconfigured, a short token or the switch off: not enabled, and nothing is sent" do
    KEYS.each { |key| ENV.delete(key) }
    assert_not LocalTranscription.enabled?
    assert_raises(LocalTranscription::Failed) { transcribe }
    configure(BASE, "short")
    assert_not LocalTranscription.configured?
    configure
    assert LocalTranscription.enabled?
    Setting.instance.update!(local_transcription_enabled: false)
    assert_not LocalTranscription.enabled?
    assert_not_requested :any, /local-transcription/
  end

  test "audio never goes to a plaintext host off the private network" do
    configure("http://stt.example.invalid:8080")
    assert_raises(LocalTranscription::Failed) { transcribe }
    assert_not_requested :any, /stt\.example\.invalid/
  end

  test "health says whether a job is in flight" do
    configure
    stub_request(:get, "#{BASE}/health").with(headers: { "Authorization" => "Bearer #{TOKEN}" })
      .to_return({ body: { ready: true, busy: true }.to_json }, { body: { ready: true, busy: false }.to_json },
        { body: { ready: true }.to_json }, { body: { ready: false }.to_json })
    assert LocalTranscription.busy?
    assert_not LocalTranscription.busy?
    assert_not LocalTranscription.busy?, "a service without the field isn't treated as busy"
    assert_raises(LocalTranscription::Failed) { LocalTranscription.busy? }
  end

  test "a transcript comes back in Scribe's shape with overlap in milliseconds" do
    configure
    endpoint = stub_request(:post, "#{BASE}/transcribe")
      .with(headers: { "Authorization" => "Bearer #{TOKEN}" })
      .to_return(body: { eligible: true, engine: "phonon-2.5-en", words: [ word("hello", 0.0, 0.4), word("hi", 1.0, 1.2, "speaker_1") ],
        overlap_spans: [ [ 1.0, 1.25 ], [ 2, 1 ], "junk" ], metrics: { audio_ms: 60_000 } }.to_json)

    result = transcribe
    assert_requested endpoint
    assert_equal "phonon-2.5-en", result.engine
    assert_equal 2, result.words.size
    assert_equal [ [ 1000, 1250 ] ], result.overlap_spans
  end

  test "a declined recording says why" do
    configure
    stub_request(:post, "#{BASE}/transcribe").to_return(body: { eligible: false, reason: "non_english", metrics: {} }.to_json)
    outcome = transcribe
    assert_kind_of LocalTranscription::Ineligible, outcome
    assert_equal "non_english", outcome.reason
  end

  test "503 is busy; other errors and malformed answers are failures" do
    configure
    stub_request(:post, "#{BASE}/transcribe").to_return(
      { status: 503, body: { error: "Busy" }.to_json },
      { status: 500, body: "{}" },
      { body: { eligible: true, engine: "phonon-2.5-en", words: [ word("x", 1.0, 0.5) ] }.to_json },
      { body: { eligible: true, engine: "whisper", words: [] }.to_json },
      { body: { eligible: true, engine: "phonon-2.5-en", words: [ word("x", 0.0, 0.5, "Daniel") ] }.to_json },
      { body: "not json" },
      { body: { eligible: true, engine: "phonon-2.5-en", words: [] }.to_json },
      { body: { eligible: true, engine: "phonon-2.5-en", words: [ { "type" => "spacing", "text" => " ", "start" => 0, "end" => 0, "speaker_id" => "speaker_0" } ] }.to_json }
    )
    assert_raises(LocalTranscription::Busy) { transcribe }
    7.times { assert_raises(LocalTranscription::Failed) { transcribe } }
  end

  test "a dropped connection is a failure, not busy" do
    configure
    stub_request(:post, "#{BASE}/transcribe").to_raise(Errno::ECONNRESET)
    assert_raises(LocalTranscription::Failed) { transcribe }
  end

  test "the deadline grows with the recording" do
    assert_equal 90 + 15, LocalTranscription.deadline_for(60_000)
    assert_equal 90 + 1800, LocalTranscription.deadline_for(2 * 3_600_000)
  end

end
