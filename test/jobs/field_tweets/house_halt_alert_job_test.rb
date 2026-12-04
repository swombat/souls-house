require "test_helper"
require "support/field_tweet_helpers"

# A refused house TwitterAPI.io key tells the site admins once per halt
# (YZWlde): from either path, retried for whoever a send failed for, and
# started over only by a new halt after a resume.
class FieldTweets::HouseHaltAlertJobTest < ActiveSupport::TestCase

  include FieldTweetHelpers
  include ActionMailer::TestHelper

  setup do
    @admin = users(:site_admin_user)
    @second = users(:user_1)
    @second.update!(is_site_admin: true)
    enable_field_tweets
    @account = agents(:research_assistant).account
    @account.update!(field_tweets_house_key: true)
    @previous_factory = TweetEmbedFetchJob.client_factory
  end

  teardown { TweetEmbedFetchJob.client_factory = @previous_factory }

  def setting = Setting.instance

  def refused(status) = TwitterApiIo::Error.new("TwitterAPI.io answered #{status}", status: status)

  test "the Field and a card refused together open one halt and one alert, to each site admin" do
    source = @account.create_field_tweet_source!(handle: "danielt", created_by: users(:user_1))
    travel 15.minutes
    embed = TweetEmbed.for_status_id!("2116625402898841824")
    TweetEmbedFetchJob.client_factory = ->(_key) { Object.new.tap { |o| o.define_singleton_method(:tweets) { |_ids| raise TwitterApiIo::Error.new("TwitterAPI.io answered 402", status: 402) } } }

    assert_enqueued_jobs 1, only: FieldTweets::HouseHaltAlertJob do
      with_house_key do
        run_sync(source, FakeClient.new(refused(402)))
        TweetEmbedFetchJob.perform_now(embed.id)
      end
    end
    assert embed.reload.parked_at

    assert_emails 2 do
      FieldTweets::HouseHaltAlertJob.perform_now
    end
    mail = ActionMailer::Base.deliveries.last
    assert_match(/refused the house key/, mail.subject)
    assert_match(/run out of credit/, mail.body.to_s)
    assert_match(/admin\/settings/, mail.body.to_s)
    assert_equal [ @admin.id, @second.id ].sort, setting.field_tweets_house_halt_alerted_user_ids.sort
    assert_not FieldTweets::HouseHaltAlertJob.owed?

    assert_no_emails { FieldTweets::HouseHaltAlertJob.perform_now }
  end

  test "a 401 says the key itself was rejected, not its balance" do
    FieldTweets.house_refused!(401)
    assert_emails(2) { FieldTweets::HouseHaltAlertJob.perform_now }
    body = ActionMailer::Base.deliveries.last.body.to_s
    assert_match(/the house key itself was rejected/, body)
    assert_no_match(/run out of credit/, body)
  end

  test "a later refusal while the halt stands keeps the first episode" do
    at = Time.current.change(usec: 0)
    assert FieldTweets.house_refused!(402, now: at)
    assert_not FieldTweets.house_refused!(401, now: at + 1.hour)
    assert_equal [ at, 402 ], [ setting.field_tweets_house_halted_at, setting.field_tweets_house_halt_status ]
  end

  test "a failed send is owed again, and only to the recipient it failed for" do
    FieldTweets.house_refused!(402)
    real = FieldTweetsMailer.method(:house_key_refused)
    failing = ->(user, halted_at) { user.id == @second.id ? raise(Net::SMTPServerBusy, "busy") : real.call(user, halted_at) }
    FieldTweetsMailer.stub(:house_key_refused, failing) do
      assert_emails(1) { FieldTweets::HouseHaltAlertJob.perform_now }
    end
    assert_equal [ @admin.id ], setting.field_tweets_house_halt_alerted_user_ids
    assert FieldTweets::HouseHaltAlertJob.owed?
    assert_enqueued_with(job: FieldTweets::HouseHaltAlertJob) { FieldTweets::SweepJob.perform_now }

    assert_emails(1) { FieldTweets::HouseHaltAlertJob.perform_now }
    assert_equal ActionMailer::Base.deliveries.last.to, [ @second.email_address ]
    assert_not FieldTweets::HouseHaltAlertJob.owed?
  end

  test "someone who stopped being a site admin before the send gets nothing" do
    FieldTweets.house_refused!(402)
    @second.update!(is_site_admin: false)
    assert_emails(1) { FieldTweets::HouseHaltAlertJob.perform_now }
    assert_equal [ @admin.email_address ], ActionMailer::Base.deliveries.last.to
  end

  test "resuming ends the episode: the next refusal alerts again" do
    FieldTweets.house_refused!(402)
    FieldTweets::HouseHaltAlertJob.perform_now
    setting.update!(field_tweets_house_halted_at: nil, field_tweets_house_halt_reason: nil, field_tweets_house_halt_status: nil,
      field_tweets_house_halt_alerted_user_ids: [])
    assert_not FieldTweets::HouseHaltAlertJob.owed?

    assert FieldTweets.house_refused!(402)
    assert FieldTweets::HouseHaltAlertJob.owed?
    assert_emails(2) { FieldTweets::HouseHaltAlertJob.perform_now }
  end

  test "a missing house key gets its own words, not a refusal" do
    FieldTweets.house_refused!(nil)
    assert_emails(2) { FieldTweets::HouseHaltAlertJob.perform_now }
    mail = ActionMailer::Base.deliveries.last
    assert_match(/has no TwitterAPI.io key/, mail.subject)
    assert_match(/missing from its credentials/, mail.body.to_s)
    assert_no_match(/rejected|run out of credit/, mail.body.to_s)
  end

  test "a mail is bound to the halt the job checked: a newer halt between check and send sends nothing for the old one" do
    first = Time.current.change(usec: 0) - 1.hour
    FieldTweets.house_refused!(402, now: first)
    setting.update!(field_tweets_house_halted_at: nil, field_tweets_house_halt_alerted_user_ids: [])
    FieldTweets.house_refused!(401, now: first + 30.minutes)

    assert_no_emails { FieldTweetsMailer.house_key_refused(@admin, first).deliver_now }
    assert_emails(1) { FieldTweetsMailer.house_key_refused(@admin, first + 30.minutes).deliver_now }
    assert_match(/answered 401/, ActionMailer::Base.deliveries.last.body.to_s)
  end

  test "overlapping jobs: one sends, the other does nothing" do
    FieldTweets.house_refused!(402)
    # Another worker's session holds the lock: a raw second connection,
    # since a thread would share the test's connection and a session lock
    # is re-entrant within one session.
    params = ActiveRecord::Base.connection.raw_connection.conninfo_hash
    other = PG.connect(**params.slice(:host, :port, :dbname, :user, :password).compact_blank)
    lock = "hashtext('#{FieldTweets::HouseHaltAlertJob::LOCK_KEY}')"
    assert_equal "t", other.exec("SELECT pg_try_advisory_lock(#{lock})").getvalue(0, 0)

    assert_no_emails { FieldTweets::HouseHaltAlertJob.perform_now }
    assert FieldTweets::HouseHaltAlertJob.owed?, "nothing recorded by the job that stood aside"

    assert_equal "t", other.exec("SELECT pg_advisory_unlock(#{lock})").getvalue(0, 0)
    assert_emails(2) { FieldTweets::HouseHaltAlertJob.perform_now }
    assert_no_emails { FieldTweets::HouseHaltAlertJob.perform_now }
  ensure
    other&.close
  end

end
