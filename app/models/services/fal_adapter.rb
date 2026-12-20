require "net/http"
require "json"
require "openssl"

module Services
  # fal.ai: one API key (usually key_id:key_secret), sent as
  # Authorization: Key <api_key>. GET /v1/models/pricing?endpoint_id=fal-ai/flux/dev
  # proves the key without spending anything and needs no ADMIN/BILLING scope
  # (checked 2026-12-19: 200 with {prices: [...]} for a valid API key, 401 for
  # an invalid one). The owner revokes keys under Dashboard → Keys on fal.ai.
  class FalAdapter

    API_BASE = "https://api.fal.ai/v1".freeze
    CHECK_PATH = "/models/pricing?endpoint_id=fal-ai/flux/dev".freeze

    class Error < Services::AdapterError; end

    attr_reader :definition

    def initialize(definition)
      @definition = definition
    end

    def connection_attributes(credentials:, user:)
      api_key = credentials["api_key"].to_s.strip
      raise Error, "fal.ai API key is required" if api_key.blank?

      verify_key!(api_key)
      prefix = public_key_prefix(api_key)

      {
        external_subject_id: nil,
        external_identity: nil,
        label: prefix ? "fal.ai (#{prefix})" : "fal.ai",
        credential_kind: "api_key",
        credential_fingerprint: credential_fingerprint(api_key),
        credential_payload: { "api_key" => api_key },
        credential_metadata: {
          "credential_strategy" => definition.credential_strategy,
          "api_base" => API_BASE,
          "authority_summary" => "Calls fal.ai model endpoints (image, video, audio and other media generation) " \
                                 "billed to this fal.ai account. The house sets no spend cap."
        }
      }
    end

    def revoke(_connection)
      # fal.ai keys are managed by their owner under Dashboard → Keys on fal.ai;
      # the house removes its copy.
      true
    end

    private

    def public_key_prefix(api_key)
      key_id, secret = api_key.split(":", 2)
      return nil unless secret.present? && key_id.match?(/\A[A-Za-z0-9_-]+\z/)

      key_id.length > 8 ? "#{key_id[0, 8]}…" : key_id
    end

    def verify_key!(api_key)
      uri = URI("#{API_BASE}#{CHECK_PATH}")
      request = Net::HTTP::Get.new(uri)
      request["Authorization"] = "Key #{api_key}"
      request["Accept"] = "application/json"
      http = Net::HTTP.new(uri.hostname, uri.port)
      http.use_ssl = true
      http.open_timeout = 10
      http.read_timeout = 15
      http.max_retries = 0
      response = http.start { |connection| connection.request(request) }

      case response
      when Net::HTTPSuccess
        parsed = JSON.parse(response.body.to_s)
        raise Error, "fal.ai returned an unexpected response" unless parsed.is_a?(Hash)

        parsed
      when Net::HTTPUnauthorized, Net::HTTPForbidden
        raise Error, "fal.ai rejected this API key (#{response.code})"
      else
        # Never include the body: it may echo request headers carrying the key.
        raise Error, "fal.ai couldn't check this key (#{response.code})"
      end
    rescue JSON::ParserError
      raise Error, "fal.ai returned invalid JSON"
    rescue Timeout::Error, SystemCallError, SocketError, OpenSSL::SSL::SSLError, IOError
      raise Error, "Could not reach #{uri.hostname}"
    end

    def credential_fingerprint(api_key)
      secret = Rails.application.key_generator.generate_key("service-credential-fingerprint", 32)
      OpenSSL::HMAC.hexdigest("SHA256", secret, api_key)
    end

  end
end
