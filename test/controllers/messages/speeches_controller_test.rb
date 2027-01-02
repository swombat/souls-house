require "test_helper"
require "webmock/minitest"

# Voice mode speech (YMaddY, PR 2). ElevenLabs is stubbed at the HTTP boundary,
# as the house's other ElevenLabs tests do; the real stream's timing was
# measured from prod (YMaddY jLDkAj). Since jEDyze this is the ElevenLabs
# engine only, with the account's own key (SpeechEngine).
class Messages::SpeechesControllerTest < ActionDispatch::IntegrationTest

  STREAM_URL = %r{\Ahttps://api\.elevenlabs\.io/v1/text-to-speech/voice-123/stream\?output_format=mp3_44100_128\z}

  setup do
    Setting.instance.update!(allow_chats: true, voice_mode_scope: "account_choice", speech_engine_scope: "account_choice")
    @user = users(:user_1)
    @account = accounts(:personal_account)
    @account.update!(voice_mode_enabled: true, use_system_ai_credentials: false, openai_api_key: "sk-test-voice-mode",
      speech_engine: "elevenlabs", eleven_labs_api_key: "account-eleven-key",
      granted_plan: "partners") # ElevenLabs comes with Partners and Colleagues (SpeechEngine)
    @agent = @account.agents.create!(name: "Speaker", system_prompt: "Test", runtime: "external")
    @agent.update_column(:voice_id, "voice-123")
    @chat = @account.chats.create!(model_id: "openrouter/auto", title: "Voice")
    @chat.agents << @agent
    @reply = @chat.messages.create!(role: "assistant", agent: @agent, content: "Hello **there**.", suppress_automatic_dispatch: true)
    post login_path, params: { email_address: @user.email_address, password: "password123" }
  end

  # The house's key is stubbed only so a test would notice it being used.
  def speak(message, **params)
    ElevenLabsTts.stub(:api_key, "house-eleven-key") { get message_speech_path(message, **params) }
  end

  test "a resident reply streams back as audio from ElevenLabs, in the resident's voice, uncached" do
    stub = stub_request(:post, STREAM_URL)
      .with(headers: { "xi-api-key" => "account-eleven-key" }) { |request| JSON.parse(request.body).values_at("text", "model_id") == [ "Hello there.", ElevenLabsTts::MODEL_ID ] }
      .to_return(status: 200, body: "ID3fake-mp3-bytes", headers: { "Content-Type" => "audio/mpeg" })

    speak(@reply)

    assert_response :success
    assert_requested stub
    assert_equal "audio/mpeg", response.media_type
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "ID3fake-mp3-bytes", response.body
    assert_nil response.headers["ETag"], "an ETag means the whole reply was buffered first"
    assert_equal "no", response.headers["X-Accel-Buffering"]
    charge = SpeechCharge.sole
    assert_equal [ @account, @agent, @reply, "voice_mode", "account", "Hello there.".length ],
      [ charge.account, charge.agent, charge.message, charge.surface, charge.key_source, charge.characters ]
  end

  test "a long reply is cut for voice mode, whole for the header's speaker, and read with the resident's own delivery" do
    @agent.update!(voice_delivery: { "model_id" => "eleven_multilingual_v2", "speed" => 0.8 })
    long = @chat.messages.create!(role: "assistant", agent: @agent, content: "A sentence here. " * 120, suppress_automatic_dispatch: true)
    sent = nil
    stub_request(:post, STREAM_URL).to_return { |request| sent = JSON.parse(request.body); { status: 200, body: "ID3" } }

    speak(long)

    assert sent["text"].end_with?(Message::SpeechText::TRUNCATION_NOTE)
    speak(long, for: "read_aloud")
    assert_equal long.content.strip, sent["text"]
    assert_equal [ "eleven_multilingual_v2", 0.8 ], [ sent["model_id"], sent.dig("voice_settings", "speed") ]
  end

  test "a reply with nothing to say aloud sends nothing" do
    picture = @chat.messages.create!(role: "assistant", agent: @agent, content: "![a pear](https://example.com/pear.png)", suppress_automatic_dispatch: true)
    speak(picture)
    assert_response :no_content
  end

  test "audio that breaks off keeps what was sent, and is charged once however many chunks came" do
    broken = lambda do |*, **, &block|
      block.call("first ")
      block.call("second")
      raise ElevenLabsTts::Error, "broke off"
    end
    ElevenLabsTts.stub(:stream, broken) { get message_speech_path(@reply) }

    assert_response :success
    assert_equal "first second", response.body
    assert_equal 1, SpeechCharge.count
  end

  PAYMENT_ISSUE = { detail: { status: "payment_issue", message: "Complete the latest invoice to continue usage." } }.to_json

  test "a billing refusal is the house's only when the house's key was the one used" do
    stub_request(:post, STREAM_URL).to_return(status: 401, body: PAYMENT_ISSUE)
    speak(@reply)
    assert_response :bad_gateway
    assert_nil Setting.instance.reload.eleven_labs_house_refused_at

    @account.update!(eleven_labs_api_key: nil, house_eleven_labs_key: true)
    SpeechEngine.stub(:house_eleven_labs_key, "house-eleven-key") { get message_speech_path(@reply) }
    assert_response :bad_gateway
    assert_equal "payment_issue", Setting.instance.reload.eleven_labs_house_refusal_status
    assert_equal 0, SpeechCharge.count
  end

  test "nothing is synthesised when voice mode is off or for a human message" do
    stub = stub_request(:post, STREAM_URL)

    @account.update!(voice_mode_enabled: false)
    speak(@reply)
    assert_response :forbidden

    @account.update!(voice_mode_enabled: true)
    human = @chat.messages.create!(role: "user", user: @user, content: "Me.", suppress_automatic_dispatch: true)
    speak(human)
    assert_response :unprocessable_entity

    assert_not_requested stub
  end

  test "an ElevenLabs account missing its key, or a resident missing its voice, gets the reason, and the house key is never used" do
    stub = stub_request(:post, STREAM_URL)
    @account.update!(eleven_labs_api_key: nil)

    speak(@reply)

    assert_response :unprocessable_entity
    assert_equal "no_eleven_labs_key", response.parsed_body["reason"]

    @account.update!(eleven_labs_api_key: "account-eleven-key")
    @agent.update_column(:voice_id, nil)
    speak(@reply)
    assert_response :unprocessable_entity
    assert_equal "no_eleven_labs_voice", response.parsed_body["reason"]
    assert_not_requested stub
  end

  test "under Phonon the server never streams: the browser makes the audio" do
    stub = stub_request(:post, STREAM_URL)

    @account.update!(speech_engine: "phonon")
    speak(@reply)
    assert_response :conflict

    @account.update!(speech_engine: "elevenlabs")
    Setting.instance.update!(speech_engine_scope: "disabled")
    speak(@reply)
    assert_response :conflict, "the site has every account on Phonon"

    assert_not_requested stub
  end

  test "a resident of a Companions account set to ElevenLabs is read by Phonon, so nothing streams" do
    stub = stub_request(:post, STREAM_URL)
    @account.update!(granted_plan: nil)
    ResidentEntitlement.create!(agent: @agent, account: @account, source: "stripe", state: "active", tier: "conversation")

    speak(@reply)

    assert_response :conflict
    assert_not_requested stub
  end

  test "an ElevenLabs refusal before any audio is a 502 with no body" do
    stub_request(:post, STREAM_URL).to_return(status: 429, body: "{}")

    speak(@reply)

    assert_response :bad_gateway
    assert_empty response.body
  end

  test "a transport failure before any audio is a 502, not an empty 200" do
    [ Net::ReadTimeout, Errno::ECONNRESET, EOFError ].each do |failure|
      WebMock.reset!
      stub_request(:post, STREAM_URL).to_raise(failure)

      speak(@reply)

      assert_response :bad_gateway, "#{failure} should be a 502"
      assert_empty response.body
    end
  end

end
