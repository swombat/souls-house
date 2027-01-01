require "test_helper"

class SignupCountsTest < ActionDispatch::IntegrationTest

  BROWSER = { "User-Agent" => "Mozilla/5.0" }.freeze
  PASSWORD = { password: "A valid password", password_confirmation: "A valid password" }.freeze

  setup do
    Setting.instance.update!(allow_signups: true)
    @cache = ActiveSupport::Cache::MemoryStore.new
  end

  test "public views count requests with only fixed doors" do
    counting do
      get root_path, headers: BROWSER
      %w[home-hero home-bottom pricing].each do |door|
        get signup_path(from: door), headers: BROWSER
      end
      get signup_path(from: "private@example.org"), headers: BROWSER.merge("Referer" => "https://example.org/private")
      get signup_path(from: [ "pricing" ]), headers: BROWSER
      assert_equal %w[home_view] + [ "signup_arrival" ] * 5, events
      assert_equal %w[home-hero home-bottom pricing other other], counts.drop(1).map { |args| args.last["door"] }
      assert_not_includes counts.to_json, "private"
    end
  end

  test "ignore robots, HEAD, speculative requests, partial reloads and signed-in traffic" do
    counting do
      [ root_path, signup_path ].each do |path|
        head path, headers: BROWSER
        get path, headers: { "User-Agent" => "Googlebot/2.1" }
        get path, headers: { "User-Agent" => "facebookexternalhit/1.1" }
        %w[Purpose Sec-Purpose X-Moz X-Inertia-Prefetch X-Inertia-Partial-Data].each do |header|
          get path, headers: BROWSER.merge(header => "prefetch")
        end
      end
      sign_in users(:admin)
      get root_path, headers: BROWSER
      get signup_path, headers: BROWSER
      assert_empty events
    end
  end

  test "errors are not new arrivals" do
    counting do
      [ "not-an-email", users(:admin).email_address ].each do |email|
        post signup_path, params: { email_address: email }
        follow_redirect! headers: BROWSER.dup
      end
      get email_confirmation_path(token: "expired")
      follow_redirect! headers: BROWSER.dup
      assert_empty events
    end
  end

  test "new signup crosses devices and weeks once, even after resend and failed setup" do
    counting do
      travel_to Time.utc(2027, 1, 3, 23, 55)
      register
      travel 10.minutes
      register
      membership = Membership.last
      link = email_confirmation_path(token: membership.confirmation_token_for_url)
      phone = open_session
      phone.get link
      phone.assert_redirected_to set_password_path
      get link
      assert_redirected_to set_password_path
      phone.patch set_password_path, params: { password: "" }
      assert_equal %w[signup_requested signup_confirmed], events
      phone.patch set_password_path, params: PASSWORD
      assert membership.user.reload.password_digest?
      SignupCounts.new(membership.user).confirmed
      SignupCounts.new(membership.user).completed
      assert_equal %w[signup_requested signup_confirmed signup_completed], events
      assert_equal [ "2026-12-28" ], counts.map { |args| args.last["week"] }.uniq
      assert_nil @cache.read("signup-counts/user/#{membership.user_id}")
    end
  end

  test "an invitation accepted instead of the personal link cannot advance a signup" do
    counting do
      register
      user = User.last
      invitation = accounts(:team).memberships.create!(user:, invited_by: users(:admin), role: :member)
      get email_confirmation_path(token: invitation.confirmation_token_for_url)
      assert_redirected_to set_password_path
      patch set_password_path, params: PASSWORD
      assert user.reload.password_digest?
      assert_equal %w[signup_requested], events
    end
  end

  test "a resend does not extend the analytics window" do
    counting do
      register
      travel 49.hours
      register
      get email_confirmation_path(token: Membership.last.confirmation_token_for_url)
      assert_redirected_to set_password_path
      patch set_password_path, params: PASSWORD
      assert User.last.password_digest?
      assert_equal %w[signup_requested], events
    end
  end

  test "cache and queue failures do not block signup" do
    counting do
      @cache.stub(:write, ->(*) { raise "cache down" }) { register }
      SignupCountJob.stub(:perform_later, ->(*) { raise "queue down" }) do
        post signup_path, params: { email_address: "another@example.org" }
        assert_redirected_to check_email_path
        get email_confirmation_path(token: Membership.last.confirmation_token_for_url)
        patch set_password_path, params: PASSWORD
        assert User.last.password_digest?
      end
    end
  end

  test "no configuration, no collection" do
    SignupCountJob.stub(:configuration, nil) do
      get root_path, headers: BROWSER
      get signup_path, headers: BROWSER
      register
      assert_empty events
    end
  end

  private

  def counting(&block)
    SignupCountJob.stub(:configured?, true) { Rails.stub(:cache, @cache, &block) }
  end

  def register
    post signup_path, params: { email_address: "signup-counts@example.org" }
    assert_redirected_to check_email_path
  end

  def counts
    enqueued_jobs.select { |job| job[:job] == SignupCountJob }.pluck(:args)
  end

  def events
    counts.map(&:first)
  end

end
