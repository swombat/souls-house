require "net/http"
require "json"

# X API v2, read-only: recent search for the tweet streams the house pays
# for, since TwitterAPI.io shut down (2026-12-19, YmKGgj). The key is the
# app bearer token in the credentials (x.bearer_token).
#
# Pricing (docs.x.com/x-api/getting-started/pricing, read 2026-12-19):
# pay-per-use credits, $0.005 per post returned and $0.010 per user
# returned; nothing for a call that returns nothing, and a post or user
# already paid for that UTC day is free again (so the ledger can overstate,
# never understate).
#
# What is asked for, and what isn't, is a price decision. Posts' own
# authors come in as an expansion (one user per page for a from:handle
# search). Replied-to posts are NOT expanded: each would be billed as a read,
# and replies are most of what a person posts. The replied-to handle comes
# free from the post's mentions. Quoted and reposted posts are looked up
# afterwards, by id, only for the posts that quote or repost.
#
# Pages come back in the TwitterAPI.io shape FieldTweet.attributes_from
# reads, so collection itself doesn't change with the provider.
class XSearch

  BASE = "https://api.x.com"
  SEARCH_PATH = "/2/tweets/search/recent"
  LOOKUP_PATH = "/2/tweets"
  PAGE_SIZE = 20
  USD_PER_POST = BigDecimal("0.005")
  USD_PER_USER = BigDecimal("0.010")
  MIN_USD_PER_CALL = BigDecimal("0")
  # Recent search reaches back seven days. A window starting before
  # SEARCH_REACH ago is trimmed by Sync to TRIM_TO ago, the part it can't
  # reach recorded as a gap (Mira, Reed, #1404). The hour between them keeps
  # a trimmed window's later pages from being trimmed again, which would
  # throw away its cursor.
  SEARCH_REACH = 7.days - 1.minute
  TRIM_TO = 7.days - 1.hour
  TIMEOUT = 20

  TWEET_FIELDS = "created_at,author_id,conversation_id,in_reply_to_user_id,referenced_tweets,public_metrics,lang,attachments,note_tweet,entities"
  MEDIA_FIELDS = "type,url,preview_image_url,alt_text"

  # Same judgements as TwitterAPI.io's: 401/402/403 mean the key or its
  # credit, 429 and 5xx are worth another try.
  class Error < TwitterApiIo::Error; end

  # refusal: the status X refused the quote lookup with (401, 402, 403),
  # after the search itself was answered and billed. Sync keeps the page
  # and sends the refusal down the house-halt path.
  Page = Data.define(:tweets, :next_cursor, :has_next_page, :charge_usd, :refusal) do
    def initialize(tweets:, next_cursor:, has_next_page:, charge_usd:, refusal: nil) = super
  end

  # Earliest start recent search will take at this moment, and where a
  # window starting before it is moved to.
  def self.reach_edge(now = Time.current) = now - SEARCH_REACH
  def self.trim_edge(now = Time.current) = now - TRIM_TO

  def self.charge_for(posts, users = 0) = (USD_PER_POST * posts.to_i) + (USD_PER_USER * users.to_i)

  # The most a page can cost: its posts, as many quoted or reposted posts,
  # and an author for each of those plus the page's own.
  def self.page_reserve = charge_for(PAGE_SIZE * 2, PAGE_SIZE + 1)

  # => the search: the query string and its time window, which X takes as
  # parameters rather than operators.
  def self.window_query(handle:, since:, until_time:, replies:, quotes:, reposts:)
    parts = [ "from:#{handle}" ]
    parts << "-is:reply" unless replies
    parts << "-is:quote" unless quotes
    parts << "-is:retweet" unless reposts
    { query: parts.join(" "), start_time: since, end_time: until_time }
  end

  def initialize(bearer_token, clock: -> { Time.current })
    raise ArgumentError, "a bearer token is needed" if bearer_token.blank?

    @token = bearer_token
    @clock = clock
  end

  def search(window, cursor: nil)
    params = {
      query: window.fetch(:query), max_results: PAGE_SIZE, sort_order: "recency",
      start_time: window.fetch(:start_time).utc.iso8601, end_time: window.fetch(:end_time).utc.iso8601,
      "tweet.fields" => TWEET_FIELDS, expansions: "author_id,attachments.media_keys",
      "user.fields" => "username,name", "media.fields" => MEDIA_FIELDS
    }
    params[:next_token] = cursor if cursor.present?
    data = get(SEARCH_PATH, params)
    posts = data["data"]
    # Nothing found is said explicitly (result_count 0). A 200 carrying only
    # errors, or nothing readable, is an answer nobody could read: what it
    # cost is unknown, and the window must not move.
    meta = data["meta"]
    posts = [] if posts.nil?
    raise Error.new("X answered without a post list", status: 200) unless posts.is_a?(Array)
    if posts.empty? && !(data["errors"].blank? && meta.is_a?(Hash) && meta["result_count"] == 0)
      raise Error.new("X answered with no posts and no clear zero", status: 200)
    end

    includes = data["includes"].is_a?(Hash) ? data["includes"] : {}
    users = index(includes["users"])
    media = index(includes["media"], key: "media_key")
    related, related_charge, refusal = related_posts(posts)
    next_token = meta["next_token"].presence if meta.is_a?(Hash)

    Page.new(
      # A row that isn't a post goes through as it is, so Sync counts it as
      # rejected (FieldTweet.attributes_from) rather than it vanishing here.
      tweets: posts.map { it.is_a?(Hash) ? shape(it, users, media, related) : it },
      next_cursor: next_token, has_next_page: next_token.present?,
      charge_usd: self.class.charge_for(posts.size, users.size) + related_charge, refusal: refusal
    )
  end

  private

  def get(path, params)
    uri = URI(BASE + path)
    uri.query = URI.encode_www_form(params)
    request = Net::HTTP::Get.new(uri)
    request["Authorization"] = "Bearer #{@token}"
    request["Accept"] = "application/json"
    response = build_http(uri).start { |http| http.request(request) }

    status = response.code.to_i
    # Never the body: it may echo the request.
    raise Error.new("X answered #{status}", status: status) unless response.is_a?(Net::HTTPSuccess)

    data = JSON.parse(response.body.to_s.dup.force_encoding("UTF-8"))
    raise Error.new("X answered with something that isn't an object", status: status) unless data.is_a?(Hash)

    data
  rescue JSON::ParserError
    raise Error.new("X answered with something that isn't JSON", status: status)
  rescue Timeout::Error, SystemCallError, SocketError, OpenSSL::SSL::SSLError, IOError => e
    raise Error.new("Couldn't reach X (#{e.class.name})")
  end

  # Quoted and reposted posts, by id, with their authors, at most a page's
  # worth (page_reserve counts on it). A lookup that fails costs the page its
  # context, never the page itself. One with no answer, or an answer nobody
  # could read, may still have been billed: it is charged at the most it
  # could have cost. A refusal is passed back for the house-halt path.
  # => [{ id => post in the provider shape }, what the lookup cost, refusal status or nil]
  def related_posts(posts)
    ids = posts.select { it.is_a?(Hash) }.flat_map { refs(it).filter_map { |ref| ref["id"] if %w[quoted retweeted].include?(ref["type"]) } }
      .select { it.to_s.match?(/\A\d{1,32}\z/) }.uniq.first(PAGE_SIZE)
    return [ {}, 0, nil ] if ids.empty?

    data = get(LOOKUP_PATH, ids: ids.join(","), "tweet.fields" => "created_at,author_id,note_tweet",
      expansions: "author_id", "user.fields" => "username,name")
    # A lookup answer without a post list may still have been billed.
    raise Error.new("X answered the lookup without a post list", status: 200) unless data["data"].is_a?(Array)

    found = data["data"].select { it.is_a?(Hash) }
    users = index(data["includes"].is_a?(Hash) ? data["includes"]["users"] : nil)
    shaped = found.to_h { [ it["id"].to_s, shape(it, users, {}, {}) ] }
    [ shaped, self.class.charge_for(found.size, users.size), nil ]
  rescue Error => e
    if e.funding? then [ {}, 0, e.status ]
    elsif e.status.nil? || e.answered_ok? then [ {}, self.class.charge_for(ids.size, ids.size), nil ]
    else [ {}, 0, nil ]
    end
  end

  def shape(post, users, media, related)
    author = users[post["author_id"].to_s] || {}
    replied_to = refs(post).find { it["type"] == "replied_to" }&.dig("id")
    quoted = refs(post).find { it["type"] == "quoted" }&.dig("id")
    reposted = refs(post).find { it["type"] == "retweeted" }&.dig("id")
    metrics = post["public_metrics"].is_a?(Hash) ? post["public_metrics"] : {}
    {
      "id" => post["id"].to_s,
      "text" => (post.dig("note_tweet", "text") if post["note_tweet"].is_a?(Hash)).presence || post["text"].to_s,
      "createdAt" => post["created_at"],
      "author" => { "id" => post["author_id"].to_s, "userName" => author["username"], "name" => author["name"] }.compact,
      "isReply" => replied_to.present?,
      "inReplyToId" => replied_to,
      "inReplyToUsername" => reply_handle(post, users),
      "conversationId" => post["conversation_id"],
      "quoted_tweet" => (related[quoted.to_s] || { "id" => quoted } if quoted),
      "retweeted_tweet" => (related[reposted.to_s] || { "id" => reposted } if reposted),
      "media" => media_for(post, media),
      "likeCount" => metrics["like_count"], "retweetCount" => metrics["retweet_count"],
      "replyCount" => metrics["reply_count"], "quoteCount" => metrics["quote_count"],
      "viewCount" => metrics["impression_count"], "bookmarkCount" => metrics["bookmark_count"],
      "lang" => post["lang"]
    }.compact
  end

  def refs(post) = Array(post["referenced_tweets"]).select { it.is_a?(Hash) }

  # The replied-to account is among the post's mentions; no user read needed.
  # A reply to oneself (a thread) mentions nobody: the author is already in
  # the page's users (Reed, #1404).
  def reply_handle(post, users)
    target = post["in_reply_to_user_id"].to_s.presence or return nil
    mentions = post.dig("entities", "mentions") if post["entities"].is_a?(Hash)
    Array(mentions).find { it.is_a?(Hash) && it["id"].to_s == target }&.dig("username") || users[target]&.dig("username")
  end

  def media_for(post, media)
    keys = post["attachments"].is_a?(Hash) ? Array(post["attachments"]["media_keys"]) : []
    keys.filter_map { media[it.to_s] }.map do |item|
      { "type" => item["type"], "url" => item["url"] || item["preview_image_url"], "ext_alt_text" => item["alt_text"] }.compact
    end
  end

  def index(list, key: "id")
    Array(list).select { it.is_a?(Hash) }.to_h { [ it[key].to_s, it ] }
  end

  # No retry of its own: a search is billed, and every retry goes through
  # FieldTweets.reserve!.
  def build_http(uri)
    http = Net::HTTP.new(uri.hostname, uri.port)
    http.use_ssl = true
    http.open_timeout = TIMEOUT
    http.read_timeout = TIMEOUT
    http.max_retries = 0
    http
  end

end
