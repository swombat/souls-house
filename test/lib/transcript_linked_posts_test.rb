require "test_helper"
require "support/field_tweet_helpers"

# Linked X posts in the resident transcript (jDVOVY): residents read the
# post, the post it quotes and an X Article's body, not just the link.
class TranscriptLinkedPostsTest < ActiveSupport::TestCase

  include FieldTweetHelpers

  class FakeLookup

    attr_reader :calls

    def initialize(tweets) = (@tweets = tweets.index_by { it["id"] }; @calls = [])
    def factory = -> { self }

    def tweets(ids)
      @calls << ids
      ids.filter_map { @tweets[it] }
    end

  end

  setup do
    @agent = agents(:research_assistant)
    @chat = @agent.account.chats.create!(title: "Links", model_id: "openrouter/auto", agents: [ @agent ])
    @previous_factory = TweetEmbedFetchJob.client_factory
  end

  teardown { TweetEmbedFetchJob.client_factory = @previous_factory }

  def post(content)
    @chat.messages.create!(role: "user", user: users(:confirmed_user), content: content)
  end

  def line_for(message)
    ExternalAgentResponseRequest.new(agent: @agent, chat: @chat).send(:format_transcript_line, message)
  end

  test "a linked post that quotes an X Article puts the post, the quote and the article under the message" do
    article = "Everything continues to accelerate in AI.\n\n" + ("More. " * 2_000)
    quoting = tweet_payload("42", at: Time.utc(2026, 12, 19, 1, 48), handle: "daniel_mac8", text: "Send Elad's article to your agent.",
      "quoted_tweet" => { "id" => "77", "text" => "Some random musings", "author" => { "userName" => "eladgil" },
                          "article" => { "title" => "AI 10X acceleration in 2027", "text" => article } })
    TweetEmbedFetchJob.client_factory = FakeLookup.new([ quoting ]).factory
    TweetEmbedFetchJob.perform_now(TweetEmbed.for_status_id!("42").id)

    message = travel_to(2.hours.from_now) { post("look https://x.com/daniel_mac8/status/42") }
    line = line_for(message)

    assert_includes line, TranscriptLinkedPosts::HEADER
    assert_includes line, "- @daniel_mac8 (Daniel), 2026-12-19 01:48 UTC, https://x.com/daniel_mac8/status/42:"
    assert_includes line, "  Send Elad's article to your agent."
    assert_includes line, "  Quoting @eladgil:\n    Some random musings"
    assert_includes line, "  X Article \"AI 10X acceleration in 2027\" (the quoted post's):\n    Everything continues to accelerate in AI."
    assert_includes line, "[Cut at #{TranscriptLinkedPosts::ARTICLE_EXCERPT} of #{article.length} characters; " \
      "the whole article: `curl -s https://api.fxtwitter.com/status/77`]"
    assert_operator line.bytesize, :<, TranscriptLinkedPosts::ARTICLE_EXCERPT + 1_000
  end

  test "a fresh link the card job hasn't fetched yet is fetched for the turn; an old one says how to read it" do
    lookup = FakeLookup.new([ tweet_payload("5", at: 1.hour.ago, handle: "someone", text: "fresh words"),
                              tweet_payload("6", at: 1.hour.ago, handle: "someone", text: "old words") ])
    TweetEmbedFetchJob.client_factory = lookup.factory
    old = travel_to(1.day.ago) { post("https://x.com/someone/status/6") }
    fresh = post("https://x.com/someone/status/5")

    request = ExternalAgentResponseRequest.new(agent: @agent, chat: @chat)
    assert_includes request.send(:format_transcript_line, fresh), "  fresh words"
    assert_includes request.send(:format_transcript_line, fresh), "  fresh words"
    assert_equal [ [ "5" ] ], lookup.calls, "fetched once, however often the line is formatted"

    old_line = request.send(:format_transcript_line, old)
    assert_includes old_line, "https://x.com/i/status/6: not fetched yet; read it with `curl -s https://api.fxtwitter.com/status/6`."
    assert_equal [ [ "5" ] ], lookup.calls
  end

  test "inline fetches stop at the limit for a turn" do
    ids = %w[11 12 13 14]
    lookup = FakeLookup.new(ids.map { tweet_payload(it, at: 1.hour.ago, handle: "someone") })
    TweetEmbedFetchJob.client_factory = lookup.factory
    messages = ids.map { post("https://x.com/someone/status/#{it}") }

    request = ExternalAgentResponseRequest.new(agent: @agent, chat: @chat)
    lines = messages.map { request.send(:format_transcript_line, it) }
    assert_equal TranscriptLinkedPosts::INLINE_FETCH_LIMIT, lookup.calls.size
    assert_includes lines.last, "not fetched yet"
  end

  test "a post that doesn't exist says so, and a message without post links gets nothing" do
    TweetEmbedFetchJob.client_factory = FakeLookup.new([]).factory
    gone = post("https://x.com/someone/status/9")
    assert_includes line_for(gone), "https://x.com/i/status/9: FxTwitter has no such post"

    plain = post("no links, and `https://x.com/a/status/1` in code")
    assert_not_includes line_for(plain), TranscriptLinkedPosts::HEADER
  end

end
