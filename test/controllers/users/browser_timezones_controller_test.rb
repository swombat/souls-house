require "test_helper"

class Users::BrowserTimezonesControllerTest < ActionDispatch::IntegrationTest

  setup do
    @user = users(:user_1)
    @user.profile.update!(timezone: nil)
  end

  test "fills an empty timezone and records where it came from" do
    sign_in @user
    assert_difference -> { AuditLog.where(action: "update_timezone").count }, 1 do
      post user_browser_timezone_path, params: { timezone: "Europe/Madrid" }, as: :json
    end

    assert_response :success
    assert_equal({ "timezone" => "Madrid", "label" => ActiveSupport::TimeZone["Madrid"].to_s }, response.parsed_body)
    assert_equal "Madrid", @user.reload.timezone
    assert_equal "browser", AuditLog.where(action: "update_timezone").last.data["from"]
  end

  test "never replaces a timezone the person chose" do
    @user.profile.update!(timezone: "London")
    sign_in @user

    assert_no_difference -> { AuditLog.count } do
      post user_browser_timezone_path, params: { timezone: "Europe/Madrid" }, as: :json
    end
    assert_response :no_content
    assert_equal "London", @user.reload.timezone
  end

  test "a stale profile object still cannot overwrite a choice saved meanwhile" do
    stale = Profile.find(@user.profile.id)
    @user.profile.update!(timezone: "London")

    assert_not stale.adopt_browser_timezone!("Europe/Madrid")
    assert_equal "London", @user.profile.reload.timezone
  end

  test "ignores UTC, GMT and nonsense" do
    sign_in @user
    [ "UTC", "Etc/UTC", "GMT", "Etc/GMT", "Etc/UCT", "Mars/Olympus", nil, { a: 1 } ].each do |timezone|
      post user_browser_timezone_path, params: { timezone: timezone }, as: :json
      assert_response :no_content
      assert_nil @user.reload.timezone
    end
  end

  test "maps listed zones by name, including the old names Chrome reports" do
    { "Europe/Zurich" => "Bern", "Asia/Calcutta" => "Chennai", "Europe/Kiev" => "Kyiv", "Asia/Katmandu" => "Kathmandu" }.each do |identifier, name|
      assert_equal name, Profile.timezone_name_for(identifier)
    end
  end

  test "maps a zone Rails does not list to one with the same clock on every day of the next two years" do
    listed = ActiveSupport::TimeZone.all.map(&:name)
    [ "Europe/Oslo", "America/Toronto", "Asia/Nicosia", *Profile::LEGACY_BROWSER_ZONES.keys ].each do |identifier|
      name = Profile.timezone_name_for(identifier)
      assert_includes listed, name, identifier
      real = TZInfo::Timezone.get(Profile::LEGACY_BROWSER_ZONES.fetch(identifier, identifier))
      saved = ActiveSupport::TimeZone[name].tzinfo
      (0...(730 * 4)).each do |step|
        time = Time.now.utc + (step * 6).hours
        assert_equal real.period_for_utc(time).utc_total_offset, saved.period_for_utc(time).utc_total_offset, "#{identifier} at #{time}"
      end
    end
  end

  test "keeps nothing for a zone whose clock no listed zone shares all year" do
    # Beirut, Gaza and Hebron match Jerusalem on most days and differ for a
    # week around the change; Lord Howe moves by half an hour.
    travel_to Time.utc(2026, 12, 22, 17) do
      %w[Asia/Beirut Asia/Gaza Asia/Hebron Australia/Lord_Howe America/Havana].each do |identifier|
        assert_nil Profile.timezone_name_for(identifier), identifier
      end
    end
  end

  test "asks a visitor to sign in" do
    post user_browser_timezone_path, params: { timezone: "Europe/Madrid" }, as: :json
    assert_nil @user.reload.timezone
  end

end
