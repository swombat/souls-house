require "test_helper"
require "webmock/minitest"

# XSearch against trimmed copies of real v2 answers (from:swombat, 19 Dec 2026).
class XSearchTest < ActiveSupport::TestCase

  SEARCH = "https://api.x.com/2/tweets/search/recent"
  LOOKUP = "https://api.x.com/2/tweets"
  NOW = Time.utc(2026, 12, 19, 20, 30)

  def client = XSearch.new("bearer-123", clock: -> { NOW })

  def window(start = NOW - 1.hour) = { query: "from:swombat -is:retweet", start_time: start, end_time: NOW - 1.minute }

  def reply_post
    {
      "author_id" => "10077242", "conversation_id" => "2134299259985903637", "created_at" => "2026-12-19T20:28:38.000Z",
      "entities" => { "mentions" => [ { "start" => 0, "end" => 10, "id" => "311830646", "username" => "u_m_a_m_i" } ] },
      "id" => "2134385441843409326", "in_reply_to_user_id" => "311830646", "lang" => "en",
      "public_metrics" => { "bookmark_count" => 0, "impression_count" => 5, "like_count" => 2, "quote_count" => 0,
                            "reply_count" => 1, "retweet_count" => 0 },
      "referenced_tweets" => [ { "id" => "2134299259985903637", "type" => "replied_to" } ],
      "text" => "@u_m_a_m_i You're on the wrong side of history."
    }
  end

  def quote_post
    {
      "author_id" => "10077242", "conversation_id" => "2134300000000000001", "created_at" => "2026-12-19T19:00:00.000Z",
      "id" => "2134300000000000001", "lang" => "en", "text" => "Short version",
      "note_tweet" => { "text" => "The long version of this post, past 280 characters." },
      "attachments" => { "media_keys" => [ "3_1" ] },
      "referenced_tweets" => [ { "id" => "2134188385765908801", "type" => "quoted" } ]
    }
  end

  def swombat = { "id" => "10077242", "name" => "Daniel Tenner", "username" => "swombat" }

  test "search: the window goes as parameters, the bearer in the header, and posts come back in the shape FieldTweet reads" do
    search = stub_request(:get, SEARCH).with(
      query: hash_including(query: "from:swombat -is:retweet", max_results: "20", start_time: "2026-12-19T19:30:00Z",
        end_time: "2026-12-19T20:29:00Z", next_token: "abc", expansions: "author_id,attachments.media_keys"),
      headers: { "Authorization" => "Bearer bearer-123" }
    ).to_return(status: 200, body: {
      data: [ reply_post, quote_post ],
      includes: { users: [ swombat ], media: [ { media_key: "3_1", type: "photo", url: "https://pbs.twimg.com/media/a.jpg", alt_text: "a kettle" } ] },
      meta: { result_count: 2, next_token: "def" }
    }.to_json)
    lookup = stub_request(:get, LOOKUP).with(query: hash_including(ids: "2134188385765908801", expansions: "author_id"))
      .to_return(status: 200, body: {
        data: [ { id: "2134188385765908801", author_id: "702785870710095872", text: "short", note_tweet: { text: "Claude Conjectures, the long text" } } ],
        includes: { users: [ { id: "702785870710095872", username: "OdedRechavi", name: "Oded" } ] }
      }.to_json)

    page = client.search(window, cursor: "abc")
    assert_requested search
    assert_requested lookup
    assert_equal [ "def", true ], [ page.next_cursor, page.has_next_page ]
    # 2 posts and 1 user from the search, 1 post and 1 user from the lookup.
    assert_equal BigDecimal("0.035"), page.charge_usd

    reply = FieldTweet.attributes_from(page.tweets.first, fetched_at: NOW)
    assert_equal [ "2134385441843409326", "swombat", "Daniel Tenner" ], reply.values_at(:provider_tweet_id, :author_handle, :author_name)
    assert reply[:is_reply]
    assert_equal [ "2134299259985903637", "u_m_a_m_i" ], reply.values_at(:in_reply_to_tweet_id, :in_reply_to_handle)
    assert_equal Time.utc(2026, 12, 19, 20, 28, 38), reply[:posted_at]
    assert_equal({ "likes" => 2, "reposts" => 0, "replies" => 1, "quotes" => 0, "views" => 5, "bookmarks" => 0 }, reply[:metrics])

    quote = FieldTweet.attributes_from(page.tweets.second, fetched_at: NOW)
    assert_equal "The long version of this post, past 280 characters.", quote[:text], "a long post's whole text"
    assert quote[:is_quote]
    assert_equal({ "id" => "2134188385765908801", "author_handle" => "OdedRechavi", "text" => "Claude Conjectures, the long text" }, quote[:related])
    assert_equal [ { "type" => "photo", "url" => "https://pbs.twimg.com/media/a.jpg", "alt" => "a kettle" } ], quote[:media]
  end

  test "a reply to oneself takes its handle from the page's own users" do
    thread = reply_post.merge("in_reply_to_user_id" => "10077242", "entities" => {})
    stub_request(:get, %r{/2/tweets/search/recent}).to_return(status: 200, body: { data: [ thread ], includes: { users: [ swombat ] }, meta: { result_count: 1 } }.to_json)
    assert_equal "swombat", FieldTweet.attributes_from(client.search(window).tweets.sole, fetched_at: NOW)[:in_reply_to_handle]
  end

  test "replied-to posts are never looked up: each would be a paid read" do
    stub_request(:get, %r{/2/tweets/search/recent}).to_return(status: 200, body: { data: [ reply_post ], includes: { users: [ swombat ] }, meta: { result_count: 1 } }.to_json)
    page = client.search(window)
    assert_not_requested :get, LOOKUP
    assert_equal [ nil, false ], [ page.next_cursor, page.has_next_page ]
    assert_equal BigDecimal("0.015"), page.charge_usd
  end

  test "an empty window is a page of nothing at no cost" do
    stub_request(:get, %r{/2/tweets/search/recent}).to_return(status: 200, body: { meta: { result_count: 0 } }.to_json)
    page = client.search(window)
    assert_equal [ [], false, BigDecimal("0") ], [ page.tweets, page.has_next_page, page.charge_usd ]
  end

  test "the window's start goes as it is: trimming to X's reach is Sync's job" do
    stub = stub_request(:get, SEARCH).with(query: hash_including(start_time: "2026-12-12T21:30:00Z"))
      .to_return(status: 200, body: { meta: { result_count: 0 } }.to_json)
    client.search(window(Time.utc(2026, 12, 12, 21, 30)))
    assert_requested stub
  end

  test "a 200 with only errors, or without an explicit zero, is an answer nobody could read" do
    [ { errors: [ { title: "failure" } ] }, { errors: [ { title: "failure" } ], meta: { result_count: 0 } }, {},
      { data: [], errors: [ { title: "failure" } ] }, { data: [] } ].each do |body|
      stub_request(:get, %r{/2/tweets/search/recent}).to_return(status: 200, body: body.to_json)
      error = assert_raises(XSearch::Error, body.inspect) { client.search(window) }
      assert error.answered_ok?
    end
  end

  test "a row that isn't a post reaches Sync, so it is counted as rejected" do
    stub_request(:get, %r{/2/tweets/search/recent}).to_return(status: 200, body: { data: [ reply_post, "junk" ], includes: { users: [ swombat ] }, meta: { result_count: 2 } }.to_json)
    page = client.search(window)
    assert_equal "junk", page.tweets.second
    assert_raises(FieldTweet::Invalid) { FieldTweet.attributes_from(page.tweets.second, fetched_at: NOW) }
  end

  test "a quote lookup with no answer costs the page its context and is charged at the most it could have cost" do
    stub_request(:get, %r{/2/tweets/search/recent}).to_return(status: 200, body: { data: [ quote_post ], includes: { users: [ swombat ] }, meta: { result_count: 1 } }.to_json)
    stub_request(:get, LOOKUP).with(query: hash_including({})).to_timeout
    page = client.search(window)
    attributes = FieldTweet.attributes_from(page.tweets.sole, fetched_at: NOW)
    assert attributes[:is_quote]
    assert_equal({ "id" => "2134188385765908801" }, attributes[:related])
    # $0.015 for the search, and one post with one author for the lookup that may have been billed.
    assert_equal BigDecimal("0.030"), page.charge_usd
    assert_nil page.refusal
  end

  test "a quote lookup answered without a readable post list is charged as uncertain, and the search is kept" do
    [ {}, { includes: "bad" }, { data: "bad" } ].each do |body|
      stub_request(:get, %r{/2/tweets/search/recent}).to_return(status: 200, body: { data: [ quote_post ], includes: { users: [ swombat ] }, meta: { result_count: 1 } }.to_json)
      stub_request(:get, %r{api\.x\.com/2/tweets\?}).to_return(status: 200, body: body.to_json)
      page = client.search(window)
      assert_equal [ 1, BigDecimal("0.030") ], [ page.tweets.size, page.charge_usd ], body.inspect
    end
    stub_request(:get, %r{api\.x\.com/2/tweets\?}).to_return(status: 200, body: { data: [], includes: "bad" }.to_json)
    assert_equal BigDecimal("0.015"), client.search(window).charge_usd, "an answered lookup that found nothing costs nothing"
  end

  test "a quote lookup X refuses comes back as a refusal, with the search kept and charged" do
    stub_request(:get, %r{/2/tweets/search/recent}).to_return(status: 200, body: { data: [ quote_post ], includes: { users: [ swombat ] }, meta: { result_count: 1 } }.to_json)
    stub_request(:get, LOOKUP).with(query: hash_including({})).to_return(status: 402)
    page = client.search(window)
    assert_equal [ 1, 402, BigDecimal("0.015") ], [ page.tweets.size, page.refusal, page.charge_usd ]
  end

  test "quoted posts are looked up a page's worth at most, so page_reserve holds" do
    quotes = (1..25).map { |n| quote_post.merge("id" => (2134300000000000100 + n).to_s, "referenced_tweets" => [ { "id" => (2134188385765908900 + n).to_s, "type" => "quoted" } ]) }
    stub_request(:get, %r{/2/tweets/search/recent}).to_return(status: 200, body: { data: quotes, includes: { users: [ swombat ] }, meta: { result_count: 25 } }.to_json)
    stub_request(:get, %r{api\.x\.com/2/tweets\?}).to_return(status: 200, body: { data: [] }.to_json)
    client.search(window)
    assert_requested(:get, %r{api\.x\.com/2/tweets\?}) { |request| request.uri.query_values["ids"].split(",").size == XSearch::PAGE_SIZE }
  end

  test "errors say the status, never the body or the token, and keep TwitterAPI.io's judgements" do
    stub_request(:get, SEARCH).with(query: hash_including({})).to_return(status: 402, body: { title: "CreditsDepleted", detail: "bearer-123" }.to_json)
    error = assert_raises(XSearch::Error) { client.search(window) }
    assert_kind_of TwitterApiIo::Error, error, "Sync rescues both the same way"
    assert_equal 402, error.status
    assert error.funding?
    assert_not_includes error.message, "bearer-123"

    stub_request(:get, SEARCH).with(query: hash_including({})).to_return(status: 429)
    assert assert_raises(XSearch::Error) { client.search(window) }.transient?

    stub_request(:get, SEARCH).with(query: hash_including({})).to_return(status: 200, body: { data: "nope" }.to_json)
    error = assert_raises(XSearch::Error) { client.search(window) }
    assert error.answered_ok?, "a 2xx nobody could read: what it cost is unknown"

    stub_request(:get, SEARCH).with(query: hash_including({})).to_timeout
    error = assert_raises(XSearch::Error) { client.search(window) }
    assert_nil error.status
    assert error.transient?
  end

  test "the query says only what to leave out; the window is separate" do
    assert_equal({ query: "from:swombat -is:reply -is:quote", start_time: NOW - 1.hour, end_time: NOW },
      XSearch.window_query(handle: "swombat", since: NOW - 1.hour, until_time: NOW, replies: false, quotes: false, reposts: true))
  end

  test "Net::HTTP never retries a billed search by itself" do
    http = client.send(:build_http, URI(SEARCH))
    assert_equal 0, http.max_retries
    assert http.use_ssl?
  end

end
