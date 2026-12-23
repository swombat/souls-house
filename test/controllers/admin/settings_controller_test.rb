require "test_helper"
require "webmock/minitest"

class Admin::SettingsControllerTest < ActionDispatch::IntegrationTest

  setup do
    @admin = users(:site_admin_user)
    @user = users(:user_1)
  end

  test "requires admin access" do
    sign_in @user
    get admin_settings_path
    assert_redirected_to root_path
  end

  test "admin can view settings" do
    sign_in @admin
    get admin_settings_path
    assert_response :success
  end

  test "admin can update settings" do
    sign_in @admin
    patch admin_settings_path, params: {
      setting: { site_name: "New Name", allow_signups: false, show_usage_in_chat: true }
    }

    assert_redirected_to admin_settings_path
    assert_equal "New Name", Setting.instance.reload.site_name
    assert_not Setting.instance.allow_signups
    assert Setting.instance.show_usage_in_chat
  end

  test "site admin can see and toggle resident witness, while omitted setting is preserved" do
    sign_in @admin

    get admin_settings_path
    assert_response :success
    assert_equal true, inertia_shared_props.fetch("setting").fetch("resident_witness_enabled")
    assert Setting.instance.reload.resident_witness_enabled?

    patch admin_settings_path, params: { setting: { resident_witness_enabled: false } }
    assert_redirected_to admin_settings_path
    assert_not Setting.instance.reload.resident_witness_enabled?

    patch admin_settings_path, params: { setting: { site_name: "Still here" } }
    assert_not Setting.instance.reload.resident_witness_enabled?

    patch admin_settings_path, params: { setting: { resident_witness_enabled: true } }
    assert_redirected_to admin_settings_path
    assert Setting.instance.reload.resident_witness_enabled?

    get admin_settings_path
    assert_equal true, inertia_shared_props.fetch("setting").fetch("resident_witness_enabled")
  end

  test "admin sets the contact form's address, and a bad one is refused" do
    sign_in @admin
    patch admin_settings_path, params: { setting: { contact_email: " operator@example.com " } }
    assert_equal "operator@example.com", Setting.instance.reload.contact_email

    patch admin_settings_path, params: { setting: { contact_email: "not an address" } }
    assert_equal "operator@example.com", Setting.instance.reload.contact_email

    patch admin_settings_path, params: { setting: { contact_email: "" } }
    assert_nil Setting.instance.reload.contact_email
  end

  test "admin switches new residents onto their own server and sets the cap" do
    sign_in @admin
    get admin_settings_path
    assert_equal false, inertia_shared_props.fetch("vm_births").fetch("enabled")

    patch admin_settings_path, params: { setting: { new_residents_on_vm: true, vm_resident_limit: 3 } }
    assert_redirected_to admin_settings_path
    setting = Setting.instance.reload
    assert setting.new_residents_on_vm?
    assert_equal 3, setting.vm_resident_limit
    assert AuditLog.where(action: "update_settings").exists?

    patch admin_settings_path, params: { setting: { vm_resident_limit: -1 } }
    assert_equal 3, Setting.instance.reload.vm_resident_limit
  end

  test "a site admin turns on scanned-page transcription with a ceiling; the moment is stamped" do
    sign_in @admin
    get admin_settings_path
    assert_equal false, inertia_shared_props.fetch("field_ocr").fetch("enabled")

    patch admin_settings_path, params: { setting: { field_ocr_enabled: true, field_ocr_daily_usd_ceiling: "2.5" } }
    assert_redirected_to admin_settings_path
    setting = Setting.instance.reload
    assert setting.field_ocr_enabled
    assert_in_delta Time.current, setting.field_ocr_enabled_at, 5.seconds
    assert_equal BigDecimal("2.5"), setting.field_ocr_daily_usd_ceiling

    patch admin_settings_path, params: { setting: { field_ocr_daily_usd_ceiling: "-1" } }
    assert_equal BigDecimal("2.5"), Setting.instance.reload.field_ocr_daily_usd_ceiling
  end

  test "a site admin sets the reflexes scope to one of three states" do
    sign_in @admin
    %w[enabled account_choice disabled].each do |scope|
      patch admin_settings_path, params: { setting: { reflexes_scope: scope } }
      assert_redirected_to admin_settings_path
      assert_equal scope, Setting.instance.reload.reflexes_scope
    end

    patch admin_settings_path, params: { setting: { reflexes_scope: "selected" } }
    assert_equal "disabled", Setting.instance.reload.reflexes_scope
  end

  test "a site admin sets the voice mode scope to one of three states" do
    sign_in @admin
    %w[disabled enabled account_choice].each do |scope|
      patch admin_settings_path, params: { setting: { voice_mode_scope: scope } }
      assert_redirected_to admin_settings_path
      assert_equal scope, Setting.instance.reload.voice_mode_scope
    end

    patch admin_settings_path, params: { setting: { voice_mode_scope: "everyone" } }
    assert_equal "account_choice", Setting.instance.reload.voice_mode_scope
  end

  test "non-admins cannot change the reflexes scope" do
    sign_in @user
    patch admin_settings_path, params: { setting: { reflexes_scope: "enabled" } }
    assert_redirected_to root_path
    assert_equal "disabled", Setting.instance.reload.reflexes_scope
  end

  test "non-admins cannot turn on scanned-page transcription" do
    sign_in @user
    patch admin_settings_path, params: { setting: { field_ocr_enabled: true } }
    assert_not Setting.instance.reload.field_ocr_enabled
  end

  test "non-admins cannot switch new residents onto their own server" do
    sign_in @user
    patch admin_settings_path, params: { setting: { new_residents_on_vm: true } }
    assert_redirected_to root_path
    assert_not Setting.instance.reload.new_residents_on_vm?
  end

  test "retired safeguard notice threshold cannot be changed through settings" do
    sign_in @admin
    original_threshold = Setting.instance.safeguard_owner_notice_threshold

    patch admin_settings_path, params: {
      setting: { site_name: "New Name", safeguard_owner_notice_threshold: original_threshold + 1 }
    }

    assert_redirected_to admin_settings_path
    assert_equal "New Name", Setting.instance.reload.site_name
    assert_equal original_threshold, Setting.instance.safeguard_owner_notice_threshold
  end

  test "admin picks the residents follow-through covers" do
    lume = agents(:research_assistant)
    other = agents(:code_reviewer)
    other.update_columns(follow_through: true)
    sign_in @admin

    patch admin_settings_path, params: {
      setting: { follow_through_scope: "selected", follow_through_resident_ids: [ "", lume.to_param ] }
    }

    assert_redirected_to admin_settings_path
    setting = Setting.instance.reload
    assert_equal "selected", setting.follow_through_scope
    assert setting.follow_through_enabled_for?(lume.reload)
    assert_not setting.follow_through_enabled_for?(other.reload), "a resident left out of the list is switched off"
    audit = AuditLog.where(action: "update_settings").last
    assert_equal [ lume.to_param ], audit.data["follow_through_on"]
    assert_equal [ other.to_param ], audit.data["follow_through_off"]

    get admin_settings_path
    listed = inertia_shared_props["follow_through_residents"].index_by { |r| r["id"] }
    assert listed[lume.to_param]["follow_through"]
    assert_equal lume.name, listed[lume.to_param]["name"]
    assert_not listed[other.to_param]["follow_through"]
  end

  test "admin switches residents on for site announcements, and off again" do
    lume = agents(:research_assistant)
    other = agents(:code_reviewer)
    other.update_columns(can_post_site_announcements: true)
    sign_in @admin

    patch admin_settings_path, params: { setting: { site_announcement_resident_ids: [ "", lume.to_param ] } }

    assert_redirected_to admin_settings_path
    assert lume.reload.can_post_site_announcements?
    assert_not other.reload.can_post_site_announcements?, "a resident left out of the list is switched off"
    audit = AuditLog.where(action: "update_settings").last
    assert_equal [ lume.to_param ], audit.data["site_announcements_on"]
    assert_equal [ other.to_param ], audit.data["site_announcements_off"]

    get admin_settings_path
    listed = inertia_shared_props["site_announcement_residents"].index_by { |r| r["id"] }
    assert listed[lume.to_param]["can_post_site_announcements"]
    assert_not listed[other.to_param]["can_post_site_announcements"]

    patch admin_settings_path, params: { setting: { site_announcement_resident_ids: [ "" ] } }
    assert_not lume.reload.can_post_site_announcements?
  end

  test "a site's settings form without the list leaves the switches alone" do
    lume = agents(:research_assistant)
    lume.update_columns(can_post_site_announcements: true)
    sign_in @admin

    patch admin_settings_path, params: { setting: { site_name: "Still here" } }

    assert lume.reload.can_post_site_announcements?
  end

  # The picker lists only active residents, so its list can never name an
  # inactive one. Saving must not read that absence as "switch it off".
  test "saving the list leaves the mark on a resident the page does not show" do
    hidden = agents(:inactive_agent)
    assert_not hidden.active?
    hidden.update_columns(backup_never_removed: true)
    lume = agents(:research_assistant)
    sign_in @admin

    get admin_settings_path
    assert_not_includes inertia_shared_props["backup_never_removed_residents"].pluck("id"), hidden.to_param

    patch admin_settings_path, params: { setting: { backup_never_removed_resident_ids: [ "", lume.to_param ] } }
    assert hidden.reload.backup_never_removed?
    patch admin_settings_path, params: { setting: { backup_never_removed_resident_ids: [ "" ] } }
    assert hidden.reload.backup_never_removed?
    assert_not lume.reload.backup_never_removed?
  end

  test "a non-admin cannot change whose backups are never removed" do
    lume = agents(:research_assistant)
    other = agents(:code_reviewer)
    other.update_columns(backup_never_removed: true)
    sign_in @user

    patch admin_settings_path, params: { setting: { backup_never_removed_resident_ids: [ "", lume.to_param ] } }

    assert_redirected_to root_path
    assert_not lume.reload.backup_never_removed?
    assert other.reload.backup_never_removed?
  end

  test "admin picks the residents whose backups are never removed" do
    lume = agents(:research_assistant)
    other = agents(:code_reviewer)
    other.update_columns(backup_never_removed: true)
    sign_in @admin

    patch admin_settings_path, params: { setting: { backup_never_removed_resident_ids: [ "", lume.to_param ] } }

    assert_redirected_to admin_settings_path
    assert lume.reload.backup_never_removed?
    assert_not other.reload.backup_never_removed?, "a resident left out of the list is switched off"
    audit = AuditLog.where(action: "update_settings").last
    assert_equal [ [ lume.to_param ], [ other.to_param ] ], audit.data.values_at("backup_never_removed_on", "backup_never_removed_off")

    get admin_settings_path
    listed = inertia_shared_props["backup_never_removed_residents"].index_by { |r| r["id"] }
    assert listed[lume.to_param]["backup_never_removed"]
    assert_not listed[other.to_param]["backup_never_removed"]

    patch admin_settings_path, params: { setting: { site_name: "Still here" } }
    assert lume.reload.backup_never_removed?, "a form without the list leaves the marks alone"
  end

  test "admin sets the stalled-thread interval and picks the accounts it may read" do
    mine = accounts(:personal_account)
    other = accounts(:team_account)
    other.update_columns(stalled_sweep_enabled: true)
    sign_in @admin

    patch admin_settings_path, params: {
      setting: { stalled_sweep_minutes: 30, stalled_sweep_account_ids: [ "", mine.to_param ] }
    }

    assert_redirected_to admin_settings_path
    assert_equal 30, Setting.instance.reload.stalled_sweep_minutes
    assert mine.reload.stalled_sweep_enabled?
    assert_not other.reload.stalled_sweep_enabled?, "an account left out of the list is switched off"
    audit = AuditLog.where(action: "update_settings").last
    assert_equal [ [ mine.to_param ], [ other.to_param ] ], audit.data.values_at("stalled_sweep_on", "stalled_sweep_off")

    patch admin_settings_path, params: { setting: { stalled_sweep_minutes: 7 } }
    assert_equal 30, Setting.instance.reload.stalled_sweep_minutes
    assert mine.reload.stalled_sweep_enabled?, "a failed save or other settings leave the accounts alone"
  end

  test "saving other settings leaves the picked residents alone" do
    lume = agents(:research_assistant)
    lume.update_columns(follow_through: true)
    sign_in @admin

    patch admin_settings_path, params: { setting: { site_name: "Elsewhere" } }

    assert lume.reload.follow_through?
  end

  test "follow-through is off until an admin switches it on, and rejects unknown scopes" do
    setting = Setting.instance
    lume = agents(:research_assistant)
    lume.update_columns(follow_through: true)
    assert_equal "off", setting.follow_through_scope
    assert_not setting.follow_through_enabled_for?(lume)
    setting.update!(follow_through_scope: "all")
    assert setting.follow_through_enabled_for?(agents(:code_reviewer))
    assert_not setting.update(follow_through_scope: "most")
  end

  test "a site admin sets, clears and cannot give a non-https companion download address" do
    sign_in @admin
    assert_nil Setting.instance.companion_mac_download_url

    patch admin_settings_path, params: { setting: { companion_mac_download_url: "  https://example.com/c.zip " } }
    assert_redirected_to admin_settings_path
    assert_equal "https://example.com/c.zip", Setting.instance.reload.companion_mac_download_url

    patch admin_settings_path, params: { setting: { companion_mac_download_url: "http://example.com/c.zip" } }
    assert_equal "https://example.com/c.zip", Setting.instance.reload.companion_mac_download_url
    patch admin_settings_path, params: { setting: { companion_mac_download_url: "javascript:alert(1)" } }
    assert_equal "https://example.com/c.zip", Setting.instance.reload.companion_mac_download_url

    patch admin_settings_path, params: { setting: { companion_mac_download_url: "" } }
    assert_nil Setting.instance.reload.companion_mac_download_url
  end

  test "a site admin lists the host's operators for the charter page" do
    sign_in @admin
    patch admin_settings_path, params: { setting: { charter_operators: "Ada Lovelace: owns the host" } }
    assert_equal "Ada Lovelace: owns the host", Setting.instance.reload.charter_operators
    assert_equal Date.current, Setting.instance.charter_operators_updated_on

    get charter_path
    assert_equal [ "Ada Lovelace: owns the host" ], inertia_shared_props.dig("charter", "operators")
  end

  test "a site admin sets and clears the phone apps' store links, each only on its own store" do
    sign_in @admin
    ios = "https://apps.apple.com/app/souls-house/id6844099599"
    android = "https://play.google.com/store/apps/details?id=house.souls.app"

    patch admin_settings_path, params: { setting: { ios_app_url: " #{ios} ", android_app_url: android } }
    assert_equal [ ios, android ], Setting.instance.reload.values_at(:ios_app_url, :android_app_url)

    get companion_path
    assert_equal ios, inertia_shared_props.dig("site_settings", "ios_app_url")
    assert_equal android, inertia_shared_props.dig("site_settings", "android_app_url")

    [ android, "http://apps.apple.com/app/id6844099599", "https://apps.apple.com.evil.test/app/id6844099599",
      "https://apps.apple.com/us/developer/someone/id123", "https://x@apps.apple.com/app/id1", "not an address" ].each do |bad|
      patch admin_settings_path, params: { setting: { ios_app_url: bad } }
      assert_equal ios, Setting.instance.reload.ios_app_url, bad
    end
    [ ios, "https://play.google.com/store/apps/dev?id=1", "https://play.google.com.evil.test/store/apps/details?id=a.b",
      "https://play.google.com/store/apps/details?hl=en#id=house.souls", "https://play.google.com/store/apps/details?referrer=id=house.souls",
      "https://play.google.com/store/apps/details?id=" ].each do |bad|
      patch admin_settings_path, params: { setting: { android_app_url: bad } }
      assert_equal android, Setting.instance.reload.android_app_url, bad
    end

    [ "https://apps.apple.com/gb/app/souls-house/id6844099599?mt=8", "https://apps.apple.com/app/id6844099599" ].each do |good|
      patch admin_settings_path, params: { setting: { ios_app_url: good } }
      assert_equal good, Setting.instance.reload.ios_app_url
    end
    with_language = "https://play.google.com/store/apps/details?hl=en&id=house.souls.app"
    patch admin_settings_path, params: { setting: { android_app_url: with_language } }
    assert_equal with_language, Setting.instance.reload.android_app_url

    patch admin_settings_path, params: { setting: { ios_app_url: "", android_app_url: "" } }
    assert_equal [ nil, nil ], Setting.instance.reload.values_at(:ios_app_url, :android_app_url)
  end

  test "a non-admin cannot set the companion download address" do
    sign_in @user
    patch admin_settings_path, params: { setting: { companion_mac_download_url: "https://example.com/c.zip" } }
    assert_nil Setting.instance.reload.companion_mac_download_url
  end

  test "a site admin reads what the latest companion release would fill; nothing is saved" do
    stub_request(:get, CompanionRelease::LATEST_URL).to_return(status: 503)
    Rails.cache.delete("companion_release:latest")
    before = Setting.instance.reload.attributes

    sign_in @admin
    get companion_release_admin_settings_path, as: :json

    assert_response :success
    assert_match(/GitHub answered 503/, response.parsed_body["error"])
    assert_equal({}, response.parsed_body["fills"])
    assert_equal before.except("updated_at"), Setting.instance.reload.attributes.except("updated_at")
  end

  test "a non-admin cannot read the companion release" do
    sign_in @user
    get companion_release_admin_settings_path, as: :json
    assert_response :redirect
  end

  test "the early companion download needs its sha256 beside it, and both clear together" do
    sign_in @admin
    url = "https://github.com/swombat/souls-house-companion/releases/download/early-unsigned-abc/x.zip"
    sha = "AB" * 32

    patch admin_settings_path, params: { setting: { companion_mac_early_download_url: url } }
    assert_nil Setting.instance.reload.companion_mac_early_download_url

    patch admin_settings_path, params: { setting: { companion_mac_early_download_url: url,
      companion_mac_early_download_sha256: "abc" } }
    assert_nil Setting.instance.reload.companion_mac_early_download_url

    patch admin_settings_path, params: { setting: { companion_mac_early_download_url: url,
      companion_mac_early_download_sha256: sha } }
    setting = Setting.instance.reload
    assert_equal url, setting.companion_mac_early_download_url
    assert_equal "ab" * 32, setting.companion_mac_early_download_sha256
    assert_nil setting.companion_mac_download_url

    get companion_path
    assert_equal url, inertia_shared_props.dig("site_settings", "companion_mac_early_download_url")

    patch admin_settings_path, params: { setting: { companion_mac_early_download_url: "",
      companion_mac_early_download_sha256: "" } }
    assert_nil Setting.instance.reload.companion_mac_early_download_url
    assert_nil Setting.instance.companion_mac_early_download_sha256
  end


  test "each Linux download needs its own sha256, shows on every page, and clears on its own" do
    sign_in @admin
    base = "https://github.com/swombat/souls-house-companion/releases/download/early-unsigned-abc"
    installer = "#{base}/install-linux.sh"
    amd = "#{base}/souls-house-companion-dev-abc-linux-amd64.tar.gz"
    arm = "#{base}/souls-house-companion-dev-abc-linux-arm64.tar.gz"

    patch admin_settings_path, params: { setting: { companion_linux_amd64_download_url: amd } }
    assert_nil Setting.instance.reload.companion_linux_amd64_download_url

    patch admin_settings_path, params: { setting: { companion_linux_arm64_download_sha256: "cd" * 32 } }
    assert_nil Setting.instance.reload.companion_linux_arm64_download_sha256

    patch admin_settings_path, params: { setting: { companion_linux_amd64_download_url: "http://example.com/a.tar.gz",
      companion_linux_amd64_download_sha256: "ab" * 32 } }
    assert_nil Setting.instance.reload.companion_linux_amd64_download_url

    patch admin_settings_path, params: { setting: {
      companion_linux_installer_download_url: installer, companion_linux_installer_download_sha256: "EF" * 32,
      companion_linux_amd64_download_url: amd, companion_linux_amd64_download_sha256: "AB" * 32,
      companion_linux_arm64_download_url: arm, companion_linux_arm64_download_sha256: "cd" * 32
    } }
    setting = Setting.instance.reload
    assert_equal installer, setting.companion_linux_installer_download_url
    assert_equal "ef" * 32, setting.companion_linux_installer_download_sha256
    assert_equal amd, setting.companion_linux_amd64_download_url
    assert_equal "ab" * 32, setting.companion_linux_amd64_download_sha256
    assert_equal arm, setting.companion_linux_arm64_download_url
    assert_nil setting.companion_mac_early_download_url

    get companion_path
    shared = inertia_shared_props["site_settings"]
    assert_equal installer, shared["companion_linux_installer_download_url"]
    assert_equal "ef" * 32, shared["companion_linux_installer_download_sha256"]
    assert_equal amd, shared["companion_linux_amd64_download_url"]
    assert_equal "cd" * 32, shared["companion_linux_arm64_download_sha256"]

    patch admin_settings_path, params: { setting: { companion_linux_arm64_download_url: "",
      companion_linux_arm64_download_sha256: "" } }
    setting = Setting.instance.reload
    assert_nil setting.companion_linux_arm64_download_url
    assert_nil setting.companion_linux_arm64_download_sha256
    assert_equal amd, setting.companion_linux_amd64_download_url
  end

  test "each Windows download needs its own sha256, shows on every page, and clears on its own" do
    sign_in @admin
    base = "https://github.com/swombat/souls-house-companion/releases/download/v0.6.1"
    amd = "#{base}/souls-house-companion-v0.6.1-windows-amd64-setup.exe"
    arm = "#{base}/souls-house-companion-v0.6.1-windows-arm64-setup.exe"

    patch admin_settings_path, params: { setting: { companion_windows_amd64_download_url: amd } }
    assert_nil Setting.instance.reload.companion_windows_amd64_download_url

    patch admin_settings_path, params: { setting: { companion_windows_arm64_download_sha256: "cd" * 32 } }
    assert_nil Setting.instance.reload.companion_windows_arm64_download_sha256

    patch admin_settings_path, params: { setting: { companion_windows_amd64_download_url: "http://example.com/a.exe",
      companion_windows_amd64_download_sha256: "ab" * 32 } }
    assert_nil Setting.instance.reload.companion_windows_amd64_download_url

    patch admin_settings_path, params: { setting: {
      companion_windows_amd64_download_url: amd, companion_windows_amd64_download_sha256: "AB" * 32,
      companion_windows_arm64_download_url: arm, companion_windows_arm64_download_sha256: "cd" * 32
    } }
    setting = Setting.instance.reload
    assert_equal amd, setting.companion_windows_amd64_download_url
    assert_equal "ab" * 32, setting.companion_windows_amd64_download_sha256
    assert_equal arm, setting.companion_windows_arm64_download_url
    assert_equal "cd" * 32, setting.companion_windows_arm64_download_sha256

    get companion_path
    shared = inertia_shared_props["site_settings"]
    assert_equal amd, shared["companion_windows_amd64_download_url"]
    assert_equal "ab" * 32, shared["companion_windows_amd64_download_sha256"]
    assert_equal arm, shared["companion_windows_arm64_download_url"]
    assert_equal "cd" * 32, shared["companion_windows_arm64_download_sha256"]

    patch admin_settings_path, params: { setting: { companion_windows_arm64_download_url: "",
      companion_windows_arm64_download_sha256: "" } }
    setting = Setting.instance.reload
    assert_nil setting.companion_windows_arm64_download_url
    assert_nil setting.companion_windows_arm64_download_sha256
    assert_equal amd, setting.companion_windows_amd64_download_url
  end

  test "resuming the tweet halt ends its episode and fetches the cards that waited for it" do
    Setting.instance.update!(field_tweets_house_halted_at: 1.hour.ago, field_tweets_house_halt_reason: "TwitterAPI.io refused the house key (402)",
      field_tweets_house_halt_status: 402, field_tweets_house_halt_alerted_user_ids: [ @admin.id ])
    embed = TweetEmbed.for_status_id!("2116625402898841824")
    embed.park!("TwitterAPI.io answered 402")
    sign_in @admin
    get admin_settings_path
    assert_equal 1, inertia_shared_props.fetch("field_tweets").fetch("cards_waiting")

    assert_enqueued_with(job: TweetEmbedFetchJob, args: [ embed.id ]) do
      patch admin_settings_path, params: { setting: { field_tweets_resume_house: "true" } }
    end
    setting = Setting.instance.reload
    assert_equal [ nil, nil, nil, [] ], [ setting.field_tweets_house_halted_at, setting.field_tweets_house_halt_reason,
      setting.field_tweets_house_halt_status, setting.field_tweets_house_halt_alerted_user_ids ]
  end

end
