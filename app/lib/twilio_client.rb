require "net/http"
require "json"

# The house's own Twilio account (credentials twilio.*), over the REST API
# with an API key. The house holds no auth token, so it can't check Twilio's
# signature on a webhook: everything that matters is read from here instead.
class TwilioClient

  class Error < StandardError

    attr_reader :code

    def initialize(message, code: nil)
      @code = code&.to_s
      super(message)
    end

  end

  # No answer from Twilio. What was asked for may or may not have happened.
  class Unreachable < Error; end
  class NotFound < Error; end

  ALREADY_VALIDATED = "21450".freeze
  UNVERIFIED_CALLER = "21210".freeze

  HOST = "api.twilio.com".freeze

  def self.credentials
    (Rails.application.credentials.twilio || {}).to_h.symbolize_keys.slice(:account_sid, :api_key_sid, :api_key_secret)
  end

  def self.configured?
    credentials.compact_blank.size == 3
  end

  # Rings the number and waits for the code in the answer to be typed in.
  def request_validation(number, friendly_name:)
    request(Net::HTTP::Post, "OutgoingCallerIds.json", "PhoneNumber" => number, "FriendlyName" => friendly_name)
  end

  # The verified caller ID for exactly this number, or nil. except: one that
  # was just deleted and may still be listed.
  def caller_id_sid(number, except: nil)
    found = request(Net::HTTP::Get, "OutgoingCallerIds.json?#{URI.encode_www_form("PhoneNumber" => number)}")
    Array(found["outgoing_caller_ids"])
      .find { |entry| entry["phone_number"] == number && entry["sid"] != except }&.fetch("sid")
  end

  def delete_caller_id(sid)
    request(Net::HTTP::Delete, "OutgoingCallerIds/#{sid}.json")
  rescue NotFound
    nil
  end

  def create_call(from:, to:, twiml:, timeout:, time_limit:, status_callback: nil)
    request(Net::HTTP::Post, "Calls.json", {
      "From" => from, "To" => to, "Twiml" => twiml, "Timeout" => timeout, "TimeLimit" => time_limit,
      "StatusCallback" => status_callback
    }.compact)
  end

  def call(sid)
    request(Net::HTTP::Get, "Calls/#{sid}.json")
  end

  private

  def request(verb, path, form = nil)
    credentials = self.class.credentials
    raise Error, "Calling isn't set up on this house" unless self.class.configured?

    uri = URI("https://#{HOST}/2010-04-01/Accounts/#{credentials[:account_sid]}/#{path}")
    message = verb.new(uri)
    message.basic_auth(credentials[:api_key_sid], credentials[:api_key_secret])
    message.set_form_data(form) if form
    # max_retries: 0, so a slow answer never turns one GET into several.
    response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: true, open_timeout: 5, read_timeout: 10, max_retries: 0) do |http|
      http.request(message)
    end
    read(response)
  rescue SocketError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError, EOFError, IOError
    raise Unreachable, "Twilio didn't answer"
  end

  def read(response)
    raise Unreachable.new("Twilio had a problem (#{response.code})", code: response.code) if response.is_a?(Net::HTTPServerError)

    body = response.body.present? ? JSON.parse(response.body) : {}
    return body if response.is_a?(Net::HTTPSuccess)

    kind = response.is_a?(Net::HTTPNotFound) ? NotFound : Error
    raise kind.new(body["message"].presence || "Twilio refused (#{response.code})", code: body["code"] || response.code)
  rescue JSON::ParserError
    raise Unreachable, "Twilio's answer couldn't be read"
  end

end
