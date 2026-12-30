require "net/http"
require "tempfile"

module Services
  # Sends one resident request to Google with the house's token attached, so
  # the resident never holds that token. Every byte a resident gets from Google
  # passes here: checks on what may be released belong in this class.
  #
  # Only the addresses behind the products we offer are reachable. The token is
  # good for all of them, and www.googleapis.com serves much more than Drive
  # and Calendar, so that host is limited by path too. Google's /batch addresses
  # stay out: one batch hides any number of changes inside a multipart body,
  # where no check here would see them, and gws doesn't use them.
  class GoogleRelay

    class Refused < StandardError; end
    class TooLarge < StandardError; end

    METHODS = {
      "GET" => Net::HTTP::Get, "POST" => Net::HTTP::Post, "PUT" => Net::HTTP::Put,
      "PATCH" => Net::HTTP::Patch, "DELETE" => Net::HTTP::Delete
    }.freeze

    PATHS = {
      "www.googleapis.com" => %w[/drive /upload/drive /calendar /discovery],
      "gmail.googleapis.com" => %w[/gmail /upload/gmail /$discovery],
      "docs.googleapis.com" => %w[/v1/documents /$discovery],
      "sheets.googleapis.com" => %w[/v4/spreadsheets /$discovery],
      "slides.googleapis.com" => %w[/v1/presentations /$discovery],
      "meet.googleapis.com" => %w[/v2 /$discovery]
    }.freeze

    # The Recorder app's own download address, not a documented API, so only
    # this: reading one recording's audio, with that recording's id.
    RECORDING = %r{\Ahttps://usercontent\.recorder\.google\.com/download/playback/\h{8}(-\h{4}){3}-\h{12}\z}

    REQUEST_HEADERS = %w[Accept Range Content-Range If-Match If-None-Match
      X-Upload-Content-Type X-Upload-Content-Length].freeze
    RESPONSE_HEADERS = %w[Content-Type Content-Range Content-Disposition Location Range ETag Retry-After].freeze

    MAX_RESPONSE_BYTES = 200.megabytes
    OPEN_TIMEOUT = 10
    # Below kamal-proxy's 120 s, so a slow answer is reported by us.
    READ_TIMEOUT = 100

    Result = Data.define(:status, :headers, :file)

    # Reads the answer from disk as it is sent.
    class Body

      CHUNK = 64.kilobytes

      def initialize(file) = @file = file

      def each
        while (chunk = @file.read(CHUNK))
          yield chunk
        end
      end

      def close = @file.close

    end

    def self.target(url)
      return URI.parse(url) if RECORDING.match?(url.to_s)

      uri = URI.parse(url.to_s)
      prefixes = PATHS[uri.host] if uri.is_a?(URI::HTTPS) && uri.port == 443 && uri.userinfo.nil?
      raise Refused, "Only Gmail, Calendar, Drive, Docs, Sheets, Slides, Meet, and Recorder addresses can be reached" unless prefixes
      # A dot segment, plain or encoded, would let an allowed prefix lead elsewhere.
      decoded = URI::DEFAULT_PARSER.unescape(uri.path)
      raise Refused, "This Google address is not allowed" if decoded.split("/").intersect?(%w[. ..])
      raise Refused, "This Google address is not allowed" unless prefixes.any? { |prefix| uri.path == prefix || uri.path.start_with?("#{prefix}/", "#{prefix}:") }

      uri
    rescue URI::InvalidURIError
      raise Refused, "The Google address is not a valid URL"
    end

    def self.call(...) = new(...).call

    def initialize(connection:, http_method:, url:, headers: {}, body: nil, body_length: nil)
      @connection = connection
      @http_method = http_method.to_s.upcase
      @uri = self.class.target(url)
      @headers = headers
      @body = body
      @body_length = body_length.to_i
      raise Refused, "This request method is not allowed" unless METHODS.key?(@http_method)
      raise Refused, "A recording can only be read" if RECORDING.match?(url.to_s) && @http_method != "GET"
    end

    def call
      Net::HTTP.start(@uri.host, @uri.port, use_ssl: true, open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT,
        max_retries: 0) do |http|
        http.request(upstream_request) { |response| return receive(response) }
      end
    end

    private

    def upstream_request
      request = METHODS.fetch(@http_method).new(@uri)
      @headers.slice(*REQUEST_HEADERS, "Content-Type").each { |name, value| request[name] = value if value.present? }
      request["Accept-Encoding"] = "identity"
      request["Authorization"] = "Bearer #{@connection.definition.adapter.current_access_token(@connection)}"
      if @body && request.request_body_permitted?
        request.content_length = @body_length
        request.body_stream = @body if @body_length.positive?
      end
      request
    end

    def receive(response)
      # Anonymous: it has no name on disk, so a killed worker leaves nobody's mail behind.
      # create drops a binmode: option when anonymous, and the first accented letter then raises.
      file = Tempfile.create("google-relay", anonymous: true).binmode
      response.read_body do |chunk|
        raise TooLarge, "Google's answer is larger than #{MAX_RESPONSE_BYTES / 1.megabyte} MB; ask for part of it with Range" if file.size + chunk.bytesize > MAX_RESPONSE_BYTES

        file.write(chunk)
      end
      file.rewind
      headers = RESPONSE_HEADERS.filter_map { |name| [ name, response[name] ] if response[name] }.to_h
      Result.new(status: response.code.to_i, headers: headers, file: file)
    rescue StandardError
      file&.close
      raise
    end

  end
end
