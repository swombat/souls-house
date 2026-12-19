require "net/http"
require "json"

# One-post lookups through FxTwitter's public API (api.fxtwitter.com), for
# tweet cards and for the post text residents read in their transcript.
#
# Why this and not TwitterAPI.io: TwitterAPI.io shut down on 2026-12-19
# (every call, even /oapi/my/info, answered 410 `service_discontinued`;
# jDVOVY). FxTwitter needs no key and charges nothing. It is unofficial and
# community-run, so it can rate-limit or vanish too; when it does, a card
# fails like any other transient failure and the link stays a link.
#
# #tweets returns posts in the TwitterAPI.io shape (author.userName,
# createdAt, extendedEntities.media, quoted_tweet, …) so FieldTweet's one
# normaliser reads a card the same way it reads the Field, plus an
# "article" => { "title", "text" } when the post is (or quotes) an X Article.
class FxTwitter

  BASE = "https://api.fxtwitter.com"
  TIMEOUT = 10
  MAX_ARTICLE_TEXT = 100_000
  # The post isn't there to read: deleted, suspended or private.
  NOT_THERE = [ 401, 404 ].freeze

  class Error < StandardError

    attr_reader :status

    def initialize(message, status: nil)
      super(message)
      @status = status
    end

  end

  def initialize(timeout: TIMEOUT)
    @timeout = timeout
  end

  # Every lookup in the block, on this thread, ends within seconds of wall
  # clock, all of them together: a read timeout alone restarts with each
  # byte, so a slow trickle could hold a resident's wake far past it (Mira,
  # #1400). Used by TranscriptLinkedPosts for its inline fetches.
  def self.within(seconds)
    previous = Thread.current[:fx_twitter_deadline]
    mine = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds.to_f
    Thread.current[:fx_twitter_deadline] = previous ? [ previous, mine ].min : mine
    yield
  ensure
    Thread.current[:fx_twitter_deadline] = previous
  end

  def self.seconds_left
    deadline = Thread.current[:fx_twitter_deadline] or return nil
    deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  # ids: one or more status ids. => the posts that exist, in the
  # TwitterAPI.io shape. One request per id; FxTwitter has no batch lookup.
  def tweets(ids)
    ids = Array(ids).map(&:to_s)
    raise ArgumentError, "tweet ids must be digits" unless ids.any? && ids.all? { it.match?(/\A\d{1,32}\z/) }

    ids.filter_map { tweet(it) }
  end

  def tweet(id)
    uri = URI("#{BASE}/status/#{id}")
    request = Net::HTTP::Get.new(uri)
    request["Accept"] = "application/json"
    request["User-Agent"] = "#{Setting.instance.site_name} (link previews)"
    limit = [ @timeout, self.class.seconds_left ].compact.min
    raise Error.new("No time left to ask FxTwitter") unless limit.positive?

    response = Timeout.timeout(limit) { build_http(uri, limit).start { |http| http.request(request) } }

    status = response.code.to_i
    return nil if NOT_THERE.include?(status)
    raise Error.new("FxTwitter answered #{status}", status: status) unless response.is_a?(Net::HTTPSuccess)

    data = JSON.parse(response.body)
    post = data.is_a?(Hash) ? data["tweet"] : nil
    return nil if post.nil? && NOT_THERE.include?(data.is_a?(Hash) ? data["code"].to_i : 0)
    raise Error.new("FxTwitter answered without a post", status: status) unless post.is_a?(Hash)

    begin
      self.class.shape(post)
    rescue TypeError, NoMethodError, ArgumentError => e
      # A post whose parts aren't the shapes we read: FxTwitter changed or
      # answered oddly. Retried like any other bad answer (Sol, #1400).
      raise Error.new("FxTwitter answered a post we couldn't read (#{e.class.name})", status: status)
    end
  rescue JSON::ParserError
    raise Error.new("FxTwitter answered with something that isn't JSON", status: status)
  rescue Timeout::Error, SystemCallError, SocketError, OpenSSL::SSL::SSLError, IOError => e
    raise Error.new("Couldn't reach FxTwitter (#{e.class.name})")
  end

  # FxTwitter's post → the TwitterAPI.io shape FieldTweet.attributes_from reads.
  def self.shape(post, quoted: false)
    author = post["author"].is_a?(Hash) ? post["author"] : {}
    shaped = {
      "id" => post["id"].to_s,
      "text" => post["text"].to_s,
      "createdAt" => post["created_at"],
      "lang" => post["lang"],
      "author" => { "userName" => author["screen_name"], "name" => author["name"], "id" => author["id"] }.compact,
      "inReplyToId" => post["replying_to_status"],
      "inReplyToUsername" => post["replying_to"],
      "isReply" => post["replying_to_status"].present?,
      "likeCount" => post["likes"], "retweetCount" => post["retweets"], "replyCount" => post["replies"],
      "quoteCount" => post["quotes"], "viewCount" => post["views"],
      "extendedEntities" => { "media" => media(post) }
    }.compact
    shaped["article"] = article(post["article"]) if post["article"].is_a?(Hash)
    shaped["quoted_tweet"] = shape(post["quote"], quoted: true) if !quoted && post["quote"].is_a?(Hash)
    shaped.compact
  end

  # Photos by their own URL, videos and GIFs by their thumbnail: a card shows
  # a still, never plays.
  def self.media(post)
    media = post["media"]
    list = media.is_a?(Hash) ? media["all"] : nil
    return [] unless list.is_a?(Array)

    list.filter_map do |item|
      next unless item.is_a?(Hash)

      url = item["type"] == "photo" ? item["url"] : item["thumbnail_url"]
      next if url.blank?

      { "type" => item["type"].to_s, "media_url_https" => url, "ext_alt_text" => item["altText"] }.compact
    end
  end

  # An X Article's body arrives as Draft.js blocks; its text is the blocks'
  # text, one paragraph each.
  def self.article(article)
    content = article["content"]
    blocks = content.is_a?(Hash) ? content["blocks"] : nil
    body = Array(blocks).filter_map { it["text"].to_s.strip.presence if it.is_a?(Hash) }.join("\n\n")
    body = article["preview_text"].to_s if body.blank?
    title = clean(article["title"]).strip
    body = clean(body)
    return nil if title.blank? && body.blank?

    { "title" => title.first(300).presence, "text" => body.first(MAX_ARTICLE_TEXT).presence }.compact
  end

  # Postgres refuses NUL in text, and a bad byte breaks every later string op.
  def self.clean(value)
    value.to_s.dup.force_encoding(Encoding::UTF_8).scrub("").delete("\u0000")
  end

  private

  def build_http(uri, timeout = @timeout)
    http = Net::HTTP.new(uri.hostname, uri.port)
    http.use_ssl = true
    http.open_timeout = timeout
    http.read_timeout = timeout
    http.max_retries = 0
    http
  end

end
