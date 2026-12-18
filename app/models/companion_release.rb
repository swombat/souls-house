require "net/http"
require "json"

# The latest published companion release on GitHub, read for Site Admin's
# Companion download card: what it can fill in, and which downloads the page
# offers from an older release.
#
# It only reads. The card puts the values in the form and the admin saves.
# A sha comes only from the release's SHA256SUMS; an asset with no line there
# is left alone and named. Neither Mac download is ever filled: the main one
# waits on a signed, notarised build opened on a clean Mac, which no checksum
# shows, and the early pair stays a hand-made choice.
class CompanionRelease

  REPO = "swombat/souls-house-companion"
  LATEST_URL = "https://api.github.com/repos/#{REPO}/releases/latest"
  SUMS_ASSET = "SHA256SUMS"
  CACHE_TTL = 10.minutes
  TIMEOUT = 5
  # Release assets redirect once, from github.com to its asset host.
  ASSET_HOSTS = [ "github.com", /\A[a-z0-9-]+\.githubusercontent\.com\z/ ].freeze

  # The settings the card may fill, and the asset name each one is in a given
  # release. A versioned name must carry that release's own tag: an older
  # tarball attached to a newer release would otherwise be filled and then
  # reported as current.
  FILLABLE = {
    companion_linux_installer: ->(_tag) { "install-linux.sh" },
    companion_linux_amd64: ->(tag) { "souls-house-companion-#{tag}-linux-amd64.tar.gz" },
    companion_linux_arm64: ->(tag) { "souls-house-companion-#{tag}-linux-arm64.tar.gz" },
    companion_windows_amd64: ->(tag) { "souls-house-companion-#{tag}-windows-amd64-setup.exe" },
    companion_windows_arm64: ->(tag) { "souls-house-companion-#{tag}-windows-arm64-setup.exe" }
  }.freeze

  # Every download the page offers, for the behind lines. The Mac ones are
  # compared but never filled.
  OFFERED = {
    companion_mac: "Mac",
    companion_mac_early: "Mac early build",
    companion_linux_installer: "Linux installer",
    companion_linux_amd64: "Linux x86-64",
    companion_linux_arm64: "Linux ARM64",
    companion_windows_amd64: "Windows x64",
    companion_windows_arm64: "Windows ARM64"
  }.freeze

  class Error < StandardError; end

  class << self

    attr_writer :fetcher

    # GET a URL, returning [status, body, location]. Swappable in tests.
    def fetcher
      @fetcher ||= method(:http_get)
    end

    # The card's payload. Never raises: an unreadable release is an `error`
    # with nothing to fill.
    def status(setting = Setting.instance)
      release = Rails.cache.fetch("companion_release:latest", expires_in: CACHE_TTL, skip_nil: true) { read }
      release.merge(behind: behind(setting, release[:tag], release[:fills]))
    rescue Error, JSON::ParserError, URI::InvalidURIError, SocketError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError, Net::HTTPError => e
      { error: "Couldn't read the latest companion release: #{e.message}", tag: nil, fills: {}, unfilled: [], behind: [] }
    end

    # The version an address offers, from a release path (/download/v0.5.3/)
    # or an asset name (…-v0.5.3-…); nil when neither says.
    def version_in(url)
      return nil if url.blank?

      url[%r{/download/(v\d+(?:\.\d+)*)/}, 1] || url[/-(v\d+(?:\.\d+)*)-/, 1]
    end

    private

    def read
      code, body = fetcher.call(LATEST_URL)
      raise Error, "GitHub answered #{code}" unless code == 200

      release = JSON.parse(body)
      tag = release["tag_name"].to_s
      # /releases/latest skips drafts and prereleases already; this keeps a
      # changed endpoint from offering one.
      raise Error, "#{tag} is a draft or prerelease" if release["draft"] || release["prerelease"]
      raise Error, "the release has no tag" if tag.blank?

      assets = Array(release["assets"]).to_h { |a| [ a["name"].to_s, a["browser_download_url"].to_s ] }
      sums_url = assets[SUMS_ASSET]
      raise Error, "#{tag} has no #{SUMS_ASSET}" if sums_url.blank?

      sums = parse_sums(download(sums_url))
      fills = {}
      unfilled = []
      FILLABLE.each do |key, asset_name|
        name = asset_name.call(tag)
        url = assets[name]
        if url.nil?
          unfilled << { key: key.to_s, asset: name, reason: "not in #{tag}" }
        elsif sums[name].nil?
          unfilled << { key: key.to_s, asset: name, reason: "no line in #{SUMS_ASSET}" }
        elsif !url.start_with?("https://") || !url.include?("/download/#{tag}/")
          unfilled << { key: key.to_s, asset: name, reason: "address is not an https #{tag} download" }
        else
          fills[key.to_s] = { url:, sha256: sums[name], asset: name }
        end
      end

      { error: nil, tag:, published_at: release["published_at"], html_url: release["html_url"], fills:, unfilled: }
    end

    # "<64 hex>  <name>" per line (sha256sum's format; "*name" in binary mode).
    def parse_sums(text)
      text.to_s.each_line.filter_map do |line|
        sha, name = line.strip.split(/\s+\*?/, 2)
        [ name, sha.downcase ] if name.present? && sha&.match?(/\A\h{64}\z/)
      end.to_h
    end

    # Follows redirects, but only ever fetches https on GitHub's own hosts:
    # the first address as much as any redirect.
    def download(url, redirects: 2)
      target = URI(url)
      unless target.scheme == "https" && ASSET_HOSTS.any? { |host| host === target.host }
        raise Error, "#{SUMS_ASSET} is at #{target.scheme}://#{target.host}, not GitHub"
      end

      code, body, location = fetcher.call(url)
      return body if code == 200
      raise Error, "#{SUMS_ASSET} answered #{code}" unless (300..399).cover?(code) && location.present? && redirects.positive?

      download(URI.join(url, location).to_s, redirects: redirects - 1)
    end

    def behind(setting, tag, fills)
      return [] if tag.blank?

      OFFERED.filter_map do |key, label|
        url = setting[:"#{key}_download_url"]
        offered = version_in(url)
        if url.blank?
          # Mac waits on a signed build, the early pair is optional: a blank
          # there is a choice. Elsewhere it's a gap only if this release has
          # something to fill it with.
          next unless fills.key?(key.to_s)

          { key: key.to_s, label:, offered: nil, published: tag, line: "#{label}: page offers nothing; #{tag} is published" }
        elsif offered != tag
          { key: key.to_s, label:, offered:, published: tag,
            line: "#{label}: page offers #{offered || 'an unversioned address'}; #{tag} is published" }
        end
      end
    end

    def http_get(url)
      uri = URI(url)
      request = Net::HTTP::Get.new(uri)
      request["Accept"] = "application/vnd.github+json" if uri.host == "api.github.com"
      request["User-Agent"] = "companion-release-check"
      response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: true, open_timeout: TIMEOUT, read_timeout: TIMEOUT) do |http|
        http.request(request)
      end
      [ response.code.to_i, response.body, response["location"] ]
    end

  end

end
