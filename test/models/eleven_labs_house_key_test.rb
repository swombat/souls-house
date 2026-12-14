require "test_helper"
require "webmock/minitest"

# ElevenLabs refusing the house key for billing tells the site admins once
# per episode; the next success ends it (jNyvde, after eqZLRj).
class ElevenLabsHouseKeyTest < ActiveSupport::TestCase

  include ActionMailer::TestHelper
  include ActiveJob::TestHelper

  PAYMENT_ISSUE = {
    detail: {
      status: "payment_issue",
      message: "Your subscription has a failed or incomplete payment. Complete the latest invoice to continue usage."
    }
  }.to_json

  setup do
    @admin = users(:site_admin_user)
    @second = users(:user_1)
    @second.update!(is_site_admin: true)
  end

  def setting = Setting.instance.reload

  def transcribe_with(status, body)
    stub_request(:post, ElevenLabsStt::API_URL).to_return(status:, body:)
    Rails.application.credentials.stub(:dig, "house-key") do
      ElevenLabsStt.transcribe(StringIO.new("audio"))
    rescue ElevenLabsStt::Error
      nil
    end
  end

  test "a billing refusal opens one episode and one alert, however many requests are refused" do
    assert_enqueued_jobs 1, only: ElevenLabs::HouseRefusalAlertJob do
      3.times { transcribe_with(401, PAYMENT_ISSUE) }
    end
    assert setting.eleven_labs_house_refused_at
    assert_equal "payment_issue", setting.eleven_labs_house_refusal_status
  end

  test "the alert reaches each site admin once, with the cause and the fix" do
    transcribe_with(401, PAYMENT_ISSUE)
    admins = ElevenLabs::HouseRefusalAlertJob.recipients.map(&:id)
    assert_includes admins, @second.id

    assert_emails admins.size do
      perform_enqueued_jobs(only: ElevenLabs::HouseRefusalAlertJob)
      ElevenLabs::HouseRefusalAlertJob.perform_now
    end
    mail = ActionMailer::Base.deliveries.last
    assert_includes mail.subject, "payment_issue"
    assert_includes mail.body.to_s, "failed or incomplete payment"
    assert_includes mail.body.to_s, "The key itself is fine"
    assert_equal admins.sort, setting.eleven_labs_house_refusal_alerted_user_ids.sort
  end

  test "a failed send is retried for that recipient only" do
    transcribe_with(401, PAYMENT_ISSUE)
    real = ElevenLabsMailer.method(:house_key_refused)
    fail_once = true
    flaky = lambda do |user, at|
      if user.id == @second.id && fail_once
        fail_once = false
        raise "smtp down"
      end
      real.(user, at)
    end

    ElevenLabsMailer.stub(:house_key_refused, flaky) do
      ElevenLabs::HouseRefusalAlertJob.perform_now
      assert ElevenLabs::HouseRefusalAlertJob.owed?
      assert_not_includes setting.eleven_labs_house_refusal_alerted_user_ids, @second.id
      assert_emails 1 do
        ElevenLabs::HouseRefusalAlertJob.perform_now
      end
    end
    assert_not ElevenLabs::HouseRefusalAlertJob.owed?
  end

  test "the next success ends the episode, and a later refusal is a new one" do
    transcribe_with(401, PAYMENT_ISSUE)
    perform_enqueued_jobs(only: ElevenLabs::HouseRefusalAlertJob)

    transcribe_with(200, { text: "hello" }.to_json)
    assert_nil setting.eleven_labs_house_refused_at
    assert_equal [], setting.eleven_labs_house_refusal_alerted_user_ids

    assert_enqueued_jobs 1, only: ElevenLabs::HouseRefusalAlertJob do
      transcribe_with(429, { detail: { status: "quota_exceeded" } }.to_json)
    end
    assert_equal "quota_exceeded", setting.eleven_labs_house_refusal_status
  end

  test "refusals that aren't billing open nothing" do
    assert_no_enqueued_jobs only: ElevenLabs::HouseRefusalAlertJob do
      transcribe_with(401, { detail: { status: "invalid_api_key" } }.to_json)
      transcribe_with(500, PAYMENT_ISSUE)
      transcribe_with(429, "{}")
    end
    assert_nil setting.eleven_labs_house_refused_at
  end

  test "an account's own key says nothing about the house's billing" do
    stub_request(:post, %r{api.elevenlabs.io/v1/text-to-speech/v1}).to_return(status: 401, body: PAYMENT_ISSUE)
    assert_raises(ElevenLabsTts::Error) { ElevenLabsTts.synthesize("Hi.", voice_id: "v1", api_key: "own") }
    assert_nil setting.eleven_labs_house_refused_at

    Rails.application.credentials.stub(:dig, "house-key") do
      assert_raises(ElevenLabsTts::Error) { ElevenLabsTts.stream("Hi.", voice_id: "v1") { } }
    end
    assert_equal "payment_issue", setting.eleven_labs_house_refusal_status
  end

  test "Scribe on the house key opens the episode too" do
    stub_request(:delete, %r{api.elevenlabs.io/v1/speech-to-text/transcripts/}).to_return(status: 401, body: PAYMENT_ISSUE)
    ElevenLabsScribe.stub(:api_key, "k") do
      assert_raises(ElevenLabsScribe::PermanentError) { ElevenLabsScribe.new.delete("tr_1") }
    end
    assert setting.eleven_labs_house_refused_at
  end

  test "no mail for an episode that has already ended, or to someone no longer a site admin" do
    transcribe_with(401, PAYMENT_ISSUE)
    at = setting.eleven_labs_house_refused_at
    @second.update!(is_site_admin: false)
    assert_nil ElevenLabsMailer.house_key_refused(@second, at).message.to
    ElevenLabsHouseKey.succeeded!
    assert_nil ElevenLabsMailer.house_key_refused(@admin, at).message.to
  end

end
