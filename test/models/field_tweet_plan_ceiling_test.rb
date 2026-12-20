require "test_helper"
require "support/field_tweet_helpers"

# House spend per account follows the account's plan (Daniel, YmKGgj
# 2026-12-20: $10 Colleagues, $5 Partners, $1 Companions).
class FieldTweetPlanCeilingTest < ActiveSupport::TestCase

  include FieldTweetHelpers

  self.use_transactional_tests = false

  setup do
    @setting_was = Setting.instance.attributes.select { |name, _| name.start_with?("field_tweets_") }
    @account = Account.create!(name: "Tweet plan #{SecureRandom.hex(4)}", account_type: "team", field_tweets_house_key: true)
    enable_field_tweets(site: "100", colleagues: nil)
    Setting.instance.update!(field_tweets_account_monthly_usd_ceiling: 1, field_tweets_partners_monthly_usd_ceiling: 5,
      field_tweets_colleagues_monthly_usd_ceiling: 10)
    @source = @account.create_field_tweet_source!(handle: "planned")
  end

  teardown do
    FieldTweetCall.where(account: @account).delete_all
    @account.destroy!
    Setting.instance.update_columns(@setting_was)
  end

  test "each plan has its own ceiling" do
    assert_equal BigDecimal("1"), FieldTweets.account_ceiling(@account)
    @account.update!(granted_plan: "partners")
    assert_equal BigDecimal("5"), FieldTweets.account_ceiling(@account)
    @account.update!(granted_plan: "colleagues")
    assert_equal BigDecimal("10"), FieldTweets.account_ceiling(@account)
  end

  test "a Colleagues account reserves past the Companions ceiling and stops at its own" do
    spend(BigDecimal("1.5"))
    with_house_key do
      assert_raises(FieldTweets::LimitReached) { FieldTweets.reserve!(@source.reload) }
      @account.update!(granted_plan: "colleagues")
      assert FieldTweets.reserve!(@source.reload)
      spend(BigDecimal("10") - FieldTweets.spent_this_month(FieldTweetCall.where(funding: "house", account: @account)))
      error = assert_raises(FieldTweets::LimitReached) { FieldTweets.reserve!(@source.reload) }
      assert_match "This account's", error.message
    end
  end

  test "the stream panel shows the account's own ceiling" do
    @account.update!(granted_plan: "partners")
    assert_equal "5.0", FieldItems.tweet_stream_json(@account)[:account_monthly_usd_ceiling]
  end

  test "the house-wide cap is the setting per Colleagues account" do
    Setting.instance.update!(field_tweets_site_monthly_usd_ceiling: 20)
    others = Account.enabled.count { it.plan.id == "colleagues" }
    assert_equal BigDecimal("20") * others, FieldTweets.site_ceiling
    @account.update!(granted_plan: "colleagues")
    assert_equal BigDecimal("20") * (others + 1), FieldTweets.site_ceiling
    @account.update!(disabled_at: Time.current)
    assert_equal BigDecimal("20") * others, FieldTweets.site_ceiling
  end

  test "with no Colleagues account the house pays for nobody" do
    FieldTweets.colleagues_count_override = 0
    assert_equal 0, FieldTweets.site_ceiling
    with_house_key do
      assert_not FieldTweets.house_available_for?(@account)
      error = assert_raises(FieldTweets::LimitReached) { FieldTweets.reserve!(@source.reload) }
      assert_match "paid by the house is off", error.message
    end
  end

  test "a second Colleagues account lifts the house-wide cap for the first" do
    second = Account.create!(name: "Tweet plan 2 #{SecureRandom.hex(4)}", account_type: "team")
    Setting.instance.update!(field_tweets_site_monthly_usd_ceiling: 1)
    @account.update!(granted_plan: "colleagues")
    others = Account.enabled.count { it.plan.id == "colleagues" }
    spend(BigDecimal(others.to_s) - BigDecimal("0.2"))
    with_house_key do
      assert_raises(FieldTweets::LimitReached) { FieldTweets.reserve!(@source.reload) }
      second.update!(granted_plan: "colleagues")
      assert FieldTweets.reserve!(@source.reload)
    end
  ensure
    second&.destroy!
  end

  private

  def spend(usd)
    FieldTweetCall.create!(account: @account, field_tweet_source: @source, funding: "house", status: "settled", charge_usd: usd)
  end

end
