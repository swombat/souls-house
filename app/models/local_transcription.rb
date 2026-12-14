require "net/http"
require "timeout"

# Client for the house's own CPU transcriber (services/local-transcription,
# jMAQOj). It takes a Field recording's file and either declines it (not a
# split-channel English call) or returns words in Scribe's shape, with the
# overlap it found. Audio only travels on the house's private network.
#
# Three answers, because they lead to different places:
# - Busy: another recording is being transcribed. Wait and ask again; never a
#   reason to pay for Scribe.
# - Ineligible / Failed: this recording goes to Scribe as it always did.
# - Result: the transcript.
#
# Errors never carry the URL, the response body or the network detail.
class LocalTranscription

  class Error < StandardError; end
  class Busy < Error; end
  class Failed < Error; end

  ENGINE_PREFIX = "phonon"
  # The service accepts up to 512 MiB, but holds the upload in memory several
  # times over (request body, parsed part, file on tmpfs) beside 1.3 GiB of
  # models in a 3 GiB container. A two-hour call in a compressed format is well
  # under this; an uncompressed one that large goes to Scribe.
  MAX_UPLOAD_BYTES = 128 * 1024 * 1024
  MAX_RESPONSE_BYTES = 64 * 1024 * 1024
  PRIVATE_HOSTS = %w[souls-house-local-transcription localhost 127.0.0.1 ::1].freeze

  Result = Data.define(:engine, :words, :overlap_spans, :metrics)
  Ineligible = Data.define(:reason, :metrics)

  def self.configured?
    ENV["LOCAL_TRANSCRIPTION_URL"].present? && ENV["LOCAL_TRANSCRIPTION_TOKEN"].to_s.length >= 24
  end

  # On in Site Admin and the accessory configured.
  def self.enabled?
    configured? && Setting.instance.local_transcription_enabled?
  end

  # Seconds to wait for one recording. About 5 CPU-minutes per audio hour was
  # measured on four threads (eqZLRj); a quarter of the duration leaves room
  # for slower calls, plus a fixed margin for decoding and the upload.
  def self.deadline_for(duration_ms)
    (duration_ms.to_i / 4000.0).ceil + 90
  end

  # The service says whether a job is in flight. Asking first is what keeps a
  # busy service from looking like a failure: a 503 sent while the upload is
  # still going reaches Net::HTTP as a broken pipe, not as a 503.
  def self.busy?
    body = request(Net::HTTP::Get, "/health", deadline: 5)
    raise Failed unless body["ready"] == true
    body["busy"] == true
  end

  def self.transcribe(path, duration_ms:, hotwords: [])
    raise Failed unless File.file?(path) && File.size(path).between?(1, MAX_UPLOAD_BYTES)

    body = File.open(path, "rb") do |file|
      request(Net::HTTP::Post, "/transcribe", deadline: deadline_for(duration_ms)) do |post|
        post.set_form(
          [ [ "audio", file, { filename: "audio" } ], [ "hotwords", Array(hotwords).first(25).to_json ] ],
          "multipart/form-data"
        )
      end
    end

    metrics = body["metrics"].is_a?(Hash) ? body["metrics"] : {}
    return Ineligible.new(reason: body["reason"].to_s.truncate(64), metrics:) if body["eligible"] == false

    engine = body["engine"].to_s
    words = body["words"]
    raise Failed unless body["eligible"] == true && engine.start_with?(ENGINE_PREFIX) && engine.length <= 32
    raise Failed unless words.is_a?(Array) && words.all? { |word| valid_word?(word) }
    # A call with nothing recognised is a failure, not an empty transcript:
    # Scribe gets a chance at it (Mira, #1306).
    raise Failed unless words.any? { |word| word["type"] == "word" && word["text"].strip.present? }

    Result.new(engine:, words:, overlap_spans: clean_spans(body["overlap_spans"]), metrics:)
  end

  def self.valid_word?(word)
    word.is_a?(Hash) && %w[word spacing].include?(word["type"]) &&
      word["start"].is_a?(Numeric) && word["end"].is_a?(Numeric) && word["end"] >= word["start"] &&
      word["text"].is_a?(String) && word["speaker_id"].to_s.match?(/\Aspeaker_\d+\z/)
  end
  private_class_method :valid_word?

  # [[start_ms, end_ms], ...]; anything malformed is dropped.
  def self.clean_spans(spans)
    Array(spans).filter_map do |span|
      next unless span.is_a?(Array) && span.size == 2 && span.all?(Numeric) && span[1] > span[0]
      [ (span[0] * 1000).round, (span[1] * 1000).round ]
    end
  end
  private_class_method :clean_spans

  def self.request(klass, path, deadline:)
    raise Failed unless configured?
    base = URI(ENV.fetch("LOCAL_TRANSCRIPTION_URL"))
    raise Failed unless base.is_a?(URI::HTTP) && base.userinfo.nil?
    raise Failed unless base.scheme == "https" || PRIVATE_HOSTS.include?(base.host)
    uri = base.dup
    uri.path = path
    req = klass.new(uri)
    req["Authorization"] = "Bearer #{ENV['LOCAL_TRANSCRIPTION_TOKEN']}"
    yield req if block_given?
    body = +""
    Timeout.timeout(deadline, Failed) do
      Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
        open_timeout: 2, read_timeout: deadline, write_timeout: 120) do |http|
        http.request(req) do |response|
          raise Busy if response.code == "503"
          raise Failed unless response.is_a?(Net::HTTPSuccess)
          response.read_body do |chunk|
            raise Failed if body.bytesize + chunk.bytesize > MAX_RESPONSE_BYTES
            body << chunk
          end
        end
      end
    end
    parsed = JSON.parse(body)
    raise Failed unless parsed.is_a?(Hash)
    parsed
  rescue Error
    raise
  rescue StandardError
    raise Failed, cause: nil
  end
  private_class_method :request

end
