require "test_helper"
require "webmock/minitest"

# FxTwitter lookups (jDVOVY), against trimmed copies of real answers
# (2026-12-19): a video post, and a post quoting an X Article.
class FxTwitterTest < ActiveSupport::TestCase

  def answer(name) = file_fixture("fxtwitter/#{name}.json").read

  test "a post comes back in the TwitterAPI.io shape the Field's normaliser reads" do
    stub_request(:get, "https://api.fxtwitter.com/status/2124215736113467815").to_return(status: 200, body: answer("video"))

    tweet = FxTwitter.new.tweets([ "2124215736113467815" ]).sole
    attrs = FieldTweet.attributes_from(tweet, fetched_at: Time.current)
    assert_equal "2124215736113467815", attrs[:provider_tweet_id]
    assert_match(/How many times should an AI answer another bot/, attrs[:text])
    assert attrs[:posted_at]
    assert_equal [ "video" ], attrs[:media].map { it["type"] }
    assert attrs[:media].first["url"].start_with?("https://pbs.twimg.com/"), "a video is shown by its thumbnail"
    assert_not attrs[:is_quote]
  end

  test "a quoted X Article comes with its title and its paragraphs, not its embeds" do
    stub_request(:get, "https://api.fxtwitter.com/status/2134103444801638642").to_return(status: 200, body: answer("quote_article"))

    tweet = FxTwitter.new.tweets([ "2134103444801638642" ]).sole
    assert_equal "daniel_mac8", tweet.dig("author", "userName")
    quoted = tweet["quoted_tweet"]
    assert_equal [ "2133665154470683001", "eladgil" ], [ quoted["id"], quoted.dig("author", "userName") ]
    assert_equal "AI 10X acceleration in 2027", quoted.dig("article", "title")
    body = quoted.dig("article", "text")
    assert body.start_with?("Everything continues to accelerate in AI.")
    assert_includes body, "\n\n", "one paragraph per block"
    assert_not body.end_with?(" "), "an atomic (image) block adds no text"
    assert_nil tweet["article"]
    assert_nil quoted["quoted_tweet"], "only one level of quoting"
  end

  test "a post that isn't there is no post; anything else is an error worth retrying" do
    stub_request(:get, %r{/status/1\z}).to_return(status: 404, body: { code: 404, message: "NOT_FOUND" }.to_json)
    stub_request(:get, %r{/status/2\z}).to_return(status: 401, body: { code: 401, message: "PRIVATE_TWEET" }.to_json)
    assert_empty FxTwitter.new.tweets(%w[1 2])

    stub_request(:get, %r{/status/3\z}).to_return(status: 503)
    assert_equal 503, assert_raises(FxTwitter::Error) { FxTwitter.new.tweets([ "3" ]) }.status

    stub_request(:get, %r{/status/4\z}).to_return(status: 200, body: "<html>")
    assert_raises(FxTwitter::Error) { FxTwitter.new.tweets([ "4" ]) }

    stub_request(:get, %r{/status/5\z}).to_timeout
    assert_nil assert_raises(FxTwitter::Error) { FxTwitter.new.tweets([ "5" ]) }.status
  end

  test "only digit ids are asked for" do
    assert_raises(ArgumentError) { FxTwitter.new.tweets([ "../admin" ]) }
  end


  test "parts in the wrong shape are left out, and a post we can't read at all is an error to retry" do
    shaped = FxTwitter.shape({ "id" => "5", "text" => "hi", "media" => [], "author" => { "screen_name" => "a" },
                               "article" => { "title" => "T\u0000itle", "content" => [ "not", "a", "hash" ], "preview_text" => "short" } })
    assert_equal [], shaped.dig("extendedEntities", "media")
    assert_equal({ "title" => "Title", "text" => "short" }, shaped["article"])

    stub_request(:get, %r{/status/6\z}).to_return(status: 200, body: { code: 200, tweet: { id: "6", text: "x", author: "nope", article: { title: 7, content: { blocks: "x" } } } }.to_json)
    assert FxTwitter.new.tweet("6")

    stub_request(:get, %r{/status/7\z}).to_return(status: 200, body: { code: 200, tweet: { id: "7", text: [ "x" ], quote: { id: "8", media: { all: 3 } } } }.to_json)
    FxTwitter.stub(:media, ->(_) { raise TypeError, "boom" }) do
      error = assert_raises(FxTwitter::Error) { FxTwitter.new.tweet("7") }
      assert_match(/couldn't read/, error.message)
    end
  end

  test "lookups inside FxTwitter.within stop at its wall-clock deadline" do
    stub_request(:get, %r{/status/9\z}).to_return(status: 200, body: answer("video"))
    error = assert_raises(FxTwitter::Error) { FxTwitter.within(0) { FxTwitter.new.tweet("9") } }
    assert_match(/No time left/, error.message)
    assert_not_requested :get, %r{/status/9\z}
    assert_nil FxTwitter.seconds_left, "the deadline ends with the block"
  end

end
