class ElevenLabsTts

  class Error < StandardError; end

  API_BASE = "https://api.elevenlabs.io/v1/text-to-speech"
  MODEL_ID = VoiceDelivery::DEFAULT_MODEL_ID
  READ_TIMEOUT = 60
  OPEN_TIMEOUT = 10

  # How the connection to ElevenLabs can fail mid-request. In a stream these
  # become Error, so the caller can answer 502 rather than an empty 200; an
  # error raised by the caller's own block (the browser going away) is not ours.
  TRANSPORT_ERRORS = [
    Net::OpenTimeout, Net::ReadTimeout, Net::HTTPBadResponse, SocketError,
    SystemCallError, EOFError, OpenSSL::SSL::SSLError
  ].freeze

  DEFAULT_VOICE_SETTINGS = VoiceDelivery::DEFAULT_VOICE_SETTINGS

  # api_key: the key SpeechEngine.eleven_labs_key chose, the account's own or
  # the house's (Account#house_eleven_labs_key). Omitted by house-paid paths
  # such as the voice picker's preview, which fall back to the house credential.
  # house: the key is the house's own (SpeechEngine::Key#house?), so its
  # refusals and successes say something about the house's ElevenLabs
  # billing (ElevenLabsHouseKey). An account may speak on the house's key
  # (Account#house_eleven_labs_key), so the key being passed in is not proof
  # it is the account's; omitted, it means "no key was passed".
  def initialize(api_key: nil, house: nil)
    @api_key = api_key
    @house = house.nil? ? api_key.blank? : house
  end

  # delivery: the resident's VoiceDelivery (agents.voice_delivery), or nil for
  # the house defaults. Gain is not ElevenLabs' to apply; see AudioGain.
  def self.synthesize(text, voice_id:, api_key: nil, delivery: nil, house: nil)
    new(api_key:, house:).synthesize(text, voice_id: voice_id, delivery:)
  end

  def synthesize(text, voice_id:, delivery: nil)
    uri = URI("#{API_BASE}/#{voice_id}")
    request = build_request(uri, text, delivery)

    response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: true,
      read_timeout: READ_TIMEOUT, open_timeout: OPEN_TIMEOUT) { |http| http.request(request) }

    handle_response(response)
  end

  def self.api_key
    Rails.application.credentials.dig(:ai, :eleven_labs, :api_token) ||
      raise(Error, "ElevenLabs API key not configured")
  end

  def self.stream(text, voice_id:, api_key: nil, delivery: nil, house: nil, &block)
    new(api_key:, house:).stream(text, voice_id: voice_id, delivery:, &block)
  end

  # Voice mode: the audio arrives in chunks as ElevenLabs makes it, so playback
  # can start at the first one (about half a second on eleven_v3, against two or
  # more for the whole file). A refusal raises before anything is yielded.
  def stream(text, voice_id:, delivery: nil)
    uri = URI("#{API_BASE}/#{voice_id}/stream?output_format=mp3_44100_128")
    request = build_request(uri, text, delivery)
    in_caller = false

    Net::HTTP.start(uri.hostname, uri.port, use_ssl: true,
      read_timeout: READ_TIMEOUT, open_timeout: OPEN_TIMEOUT) do |http|
      http.request(request) do |response|
        if response.code.to_i == 200
          # ElevenLabs accepting the request is the signal, as SpeechCharge
          # counts it: a body that breaks off later is transport, not billing.
          observe_house_key(200, nil)
        else
          handle_response(response)
        end
        response.read_body do |chunk|
          in_caller = true
          yield chunk
          in_caller = false
        end
      end
    end
  rescue *TRANSPORT_ERRORS => e
    raise if in_caller

    raise Error, "ElevenLabs stream failed: #{e.class}: #{e.message}"
  end

  private

  def build_request(uri, text, delivery)
    delivery = VoiceDelivery.for(delivery) unless delivery.is_a?(VoiceDelivery)
    request = Net::HTTP::Post.new(uri)
    request["xi-api-key"] = api_key
    request["Content-Type"] = "application/json"
    request["Accept"] = "audio/mpeg"
    request.body = {
      text: text,
      model_id: delivery.model_id,
      voice_settings: delivery.voice_settings
    }.to_json
    request
  end

  def api_key
    @api_key.presence || self.class.api_key
  end

  def handle_response(response)
    observe_house_key(response.code, response.body)
    case response.code.to_i
    when 200
      response.body
    when 401, 402, 403
      raise Error, ElevenLabsRefusal.describe(response.body, code: response.code)
    when 429
      raise Error, ElevenLabsRefusal.describe(response.body, code: response.code) if ElevenLabsRefusal.billing?(response.body)

      raise Error, "ElevenLabs rate limit exceeded. Please try again later."
    when 422
      error_msg = JSON.parse(response.body).dig("detail", "message") rescue "Invalid request"
      raise Error, "Speech synthesis failed: #{error_msg}"
    else
      Rails.logger.error("ElevenLabs TTS error: #{response.code} - #{response.body}")
      raise Error, "Speech synthesis service unavailable. Please try again."
    end
  end

  # Only a request on the house's own key says anything about the house's
  # ElevenLabs billing (ElevenLabsHouseKey); an account's key is its own.
  def observe_house_key(code, body)
    ElevenLabsHouseKey.observe(code, body) if @house
  end

end
