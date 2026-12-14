require "test_helper"
require "webmock/minitest"

# ElevenLabs answers a failed invoice with a 401, the same code as a bad
# key. The body below is the one the house account got on 10 Dec (eqZLRj).
class ElevenLabsRefusalTest < ActiveSupport::TestCase

  PAYMENT_ISSUE = {
    detail: {
      status: "payment_issue",
      message: "Your subscription has a failed or incomplete payment. Complete the latest invoice to continue usage."
    }
  }.to_json

  test "a payment issue says billing, not key, with ElevenLabs's own words" do
    said = ElevenLabsRefusal.describe(PAYMENT_ISSUE, code: 401)
    assert_includes said, "billing or quota problem (payment_issue), not a bad key"
    assert_includes said, "Complete the latest invoice to continue usage."
    assert_not_includes said, "Invalid ElevenLabs API key"
  end

  test "each status gets its own sentence" do
    body = ->(status, message = "m") { { detail: { status:, message: } }.to_json }
    assert_includes ElevenLabsRefusal.describe(body.("quota_exceeded"), code: 401), "billing or quota problem (quota_exceeded)"
    assert_includes ElevenLabsRefusal.describe(body.("missing_permissions"), code: 403), "lacks a permission"
    assert_equal "Invalid ElevenLabs API key", ElevenLabsRefusal.describe(body.("invalid_api_key"), code: 401)
    assert_equal "ElevenLabs refused the request (voice_not_found): m", ElevenLabsRefusal.describe(body.("voice_not_found"), code: 403)
  end

  UNREADABLE = [ nil, "", "not json", [ 1 ].to_json, { error: "Unauthorized" }.to_json, { detail: "forbidden" }.to_json ].freeze

  test "only a 401 with nothing readable is the bad-key sentence" do
    UNREADABLE.each do |raw|
      assert_equal "Invalid ElevenLabs API key", ElevenLabsRefusal.describe(raw, code: 401), raw.inspect
      [ 402, 403 ].each do |code|
        assert_equal "ElevenLabs refused the request (HTTP #{code}).", ElevenLabsRefusal.describe(raw, code:), [ code, raw ].inspect
      end
    end
  end

  test "callers don't call an unclassified 402 or 403 a bad key" do
    [ 402, 403 ].each do |code|
      [ "", { detail: { message: "No." } }.to_json ].each do |raw|
        stub_request(:post, ElevenLabsStt::API_URL).to_return(status: code, body: raw)
        Rails.application.credentials.stub(:dig, "k") do
          error = assert_raises(ElevenLabsStt::Error) { ElevenLabsStt.transcribe(StringIO.new("audio")) }
          assert_includes error.message, "(HTTP #{code})"
          assert_not_includes error.message, "Invalid ElevenLabs API key"
        end

        stub_request(:post, %r{api.elevenlabs.io/v1/text-to-speech/v1}).to_return(status: code, body: raw)
        error = assert_raises(ElevenLabsTts::Error) { ElevenLabsTts.synthesize("Hi.", voice_id: "v1", api_key: "k") }
        assert_includes error.message, "(HTTP #{code})"
        error = assert_raises(ElevenLabsTts::Error) { ElevenLabsTts.stream("Hi.", voice_id: "v1", api_key: "k") { } }
        assert_includes error.message, "(HTTP #{code})"
      end
    end
  end

  test "a status that isn't code-shaped is dropped" do
    assert_nil ElevenLabsRefusal.status({ detail: { status: "<b>no</b>" } }.to_json)
  end

  test "speech-to-text says the real reason" do
    stub_request(:post, ElevenLabsStt::API_URL).to_return(status: 401, body: PAYMENT_ISSUE)
    Rails.application.credentials.stub(:dig, "k") do
      error = assert_raises(ElevenLabsStt::Error) { ElevenLabsStt.transcribe(StringIO.new("audio")) }
      assert_includes error.message, "payment_issue"
    end
  end

  test "a quota sent as 429 is not called a rate limit" do
    stub_request(:post, ElevenLabsStt::API_URL)
      .to_return(status: 429, body: { detail: { status: "quota_exceeded", message: "Out of credits." } }.to_json)
    Rails.application.credentials.stub(:dig, "k") do
      error = assert_raises(ElevenLabsStt::Error) { ElevenLabsStt.transcribe(StringIO.new("audio")) }
      assert_includes error.message, "quota_exceeded"
    end
  end

  test "text-to-speech says the real reason, streamed or not" do
    stub_request(:post, %r{api.elevenlabs.io/v1/text-to-speech/v1}).to_return(status: 401, body: PAYMENT_ISSUE)
    error = assert_raises(ElevenLabsTts::Error) { ElevenLabsTts.synthesize("Hi.", voice_id: "v1", api_key: "k") }
    assert_includes error.message, "payment_issue"
    error = assert_raises(ElevenLabsTts::Error) { ElevenLabsTts.stream("Hi.", voice_id: "v1", api_key: "k") { } }
    assert_includes error.message, "payment_issue"
  end

  test "Scribe keeps the status and never the message" do
    stub_request(:delete, %r{api.elevenlabs.io/v1/speech-to-text/transcripts/}).to_return(status: 401, body: PAYMENT_ISSUE)
    ElevenLabsScribe.stub(:api_key, "k") do
      error = assert_raises(ElevenLabsScribe::PermanentError) { ElevenLabsScribe.new.delete("tr_1") }
      assert_equal "Scribe refused the request (401 payment_issue)", error.message
    end
  end

  test "Scribe still retries a 5xx whatever its body says, and stops on a 429 quota" do
    ElevenLabsScribe.stub(:api_key, "k") do
      stub_request(:delete, %r{api.elevenlabs.io/v1/speech-to-text/transcripts/}).to_return(status: 503, body: PAYMENT_ISSUE)
      assert_raises(ElevenLabsScribe::TransientError) { ElevenLabsScribe.new.delete("tr_1") }

      stub_request(:delete, %r{api.elevenlabs.io/v1/speech-to-text/transcripts/})
        .to_return(status: 429, body: { detail: { status: "quota_exceeded" } }.to_json)
      error = assert_raises(ElevenLabsScribe::PermanentError) { ElevenLabsScribe.new.delete("tr_1") }
      assert_equal "Scribe refused the request (429 quota_exceeded)", error.message
    end
  end

end
