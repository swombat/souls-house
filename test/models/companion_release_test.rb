require "test_helper"
require "webmock/minitest"

class CompanionReleaseTest < ActiveSupport::TestCase

  FIXTURES = Rails.root.join("test/fixtures/files/companion_release")
  SUMS_URL = "https://github.com/swombat/souls-house-companion/releases/download/v0.6.1/SHA256SUMS"
  ASSET_HOST_URL = "https://release-assets.githubusercontent.com/github-production-release-asset/1/sums?sig=x"

  setup do
    @release = JSON.parse(FIXTURES.join("v0.6.1.json").read)
    @sums = FIXTURES.join("v0.6.1-SHA256SUMS").read
    @setting = Setting.instance
    @setting.update!(
      companion_mac_download_url: nil,
      companion_mac_early_download_url: "https://github.com/swombat/souls-house-companion/releases/download/v0.4.4/souls.house-v0.4.4-darwin-arm64.dmg",
      companion_mac_early_download_sha256: "a" * 64,
      companion_linux_installer_download_url: "https://github.com/swombat/souls-house-companion/releases/download/v0.5.3/install-linux.sh",
      companion_linux_installer_download_sha256: "b" * 64,
      companion_windows_amd64_download_url: "https://github.com/swombat/souls-house-companion/releases/download/v0.6.1/souls-house-companion-v0.6.1-windows-amd64-setup.exe",
      companion_windows_amd64_download_sha256: "c" * 64
    )
    Rails.cache.delete("companion_release:latest")
  end

  def stub_release(release = @release, sums: @sums)
    stub_request(:get, CompanionRelease::LATEST_URL).to_return(status: 200, body: release.to_json)
    stub_request(:get, SUMS_URL).to_return(status: 302, headers: { "Location" => ASSET_HOST_URL })
    stub_request(:get, ASSET_HOST_URL).to_return(status: 200, body: sums)
  end

  test "fills Linux and Windows from the real v0.6.1 asset names, shas only from SHA256SUMS" do
    stub_release

    status = CompanionRelease.status(@setting)

    assert_nil status[:error]
    assert_equal "v0.6.1", status[:tag]
    assert_equal %w[companion_linux_installer companion_linux_amd64 companion_linux_arm64
      companion_windows_amd64 companion_windows_arm64], status[:fills].keys
    installer = status[:fills]["companion_linux_installer"]
    assert_equal "https://github.com/swombat/souls-house-companion/releases/download/v0.6.1/install-linux.sh", installer[:url]
    assert_equal "a5deb3e0e1d44a3bac905447f326d475ad89adb54954491d2129cc15477b81dc", installer[:sha256]
    arm = status[:fills]["companion_windows_arm64"]
    assert_equal "souls-house-companion-v0.6.1-windows-arm64-setup.exe", arm[:asset]
    assert_equal "ef351fb5458dfadb92efd60ad43456af84ad3526240b30c06609bf9c92787f0b", arm[:sha256]
    assert_empty status[:unfilled]
    # The dmg and zip are in the release and in SHA256SUMS; neither is offered to fill.
    assert status[:fills].keys.none? { |key| key.include?("mac") }
  end

  test "names each download the saved page offers from an older release, Mac included" do
    stub_release

    lines = CompanionRelease.status(@setting)[:behind].to_h { |item| [ item[:key], item[:line] ] }

    assert_equal "Mac early build: page offers v0.4.4; v0.6.1 is published", lines["companion_mac_early"]
    assert_equal "Linux installer: page offers v0.5.3; v0.6.1 is published", lines["companion_linux_installer"]
    assert_equal "Windows ARM64: page offers nothing; v0.6.1 is published", lines["companion_windows_arm64"]
    assert_not lines.key?("companion_windows_amd64"), "already on v0.6.1"
    assert_not lines.key?("companion_mac"), "a blank Mac main download is the signing rule, not a gap"
  end

  test "an asset with no SHA256SUMS line is left alone and named" do
    sums = @sums.lines.reject { |line| line.include?("linux-arm64") }.join
    stub_release(sums:)

    status = CompanionRelease.status(@setting)

    assert_not status[:fills].key?("companion_linux_arm64")
    assert_equal [ { key: "companion_linux_arm64", asset: "souls-house-companion-v0.6.1-linux-arm64.tar.gz",
      reason: "no line in SHA256SUMS" } ], status[:unfilled]
    assert_equal 4, status[:fills].size
  end

  test "an older versioned asset attached to a newer release is not filled as that release" do
    old = "souls-house-companion-v0.5.3-linux-amd64.tar.gz"
    release = @release.deep_dup
    asset = release["assets"].find { |a| a["name"].include?("linux-amd64") }
    asset["name"] = old
    asset["browser_download_url"] = "https://github.com/swombat/souls-house-companion/releases/download/v0.6.1/#{old}"
    stub_release(release, sums: @sums + "#{'d' * 64}  #{old}\n")

    status = CompanionRelease.status(@setting)

    assert_not status[:fills].key?("companion_linux_amd64")
    assert_equal [ { key: "companion_linux_amd64", asset: "souls-house-companion-v0.6.1-linux-amd64.tar.gz",
      reason: "not in v0.6.1" } ], status[:unfilled]
  end

  test "an asset whose address is not under the release's own tag is not filled" do
    release = @release.deep_dup
    asset = release["assets"].find { |a| a["name"] == "install-linux.sh" }
    asset["browser_download_url"] = "https://github.com/swombat/souls-house-companion/releases/download/v0.5.3/install-linux.sh"
    stub_release(release)

    status = CompanionRelease.status(@setting)

    assert_not status[:fills].key?("companion_linux_installer")
    assert_equal "address is not an https v0.6.1 download", status[:unfilled].first[:reason]
  end

  test "a prerelease or draft answering as latest fills nothing" do
    [ { "prerelease" => true }, { "draft" => true } ].each do |flag|
      Rails.cache.delete("companion_release:latest")
      stub_release(@release.merge(flag))

      status = CompanionRelease.status(@setting)

      assert_match(/v0\.6\.1 is a draft or prerelease/, status[:error])
      assert_empty status[:fills]
      assert_empty status[:behind]
    end
  end

  test "GitHub unreachable or refusing is an error, never a raise" do
    stub_request(:get, CompanionRelease::LATEST_URL).to_raise(SocketError.new("getaddrinfo failed"))
    status = CompanionRelease.status(@setting)
    assert_match(/Couldn't read the latest companion release: getaddrinfo failed/, status[:error])
    assert_empty status[:fills]

    stub_request(:get, CompanionRelease::LATEST_URL).to_return(status: 403, body: "rate limited")
    assert_match(/GitHub answered 403/, CompanionRelease.status(@setting)[:error])

    stub_request(:get, CompanionRelease::LATEST_URL).to_timeout
    assert CompanionRelease.status(@setting)[:error].present?
  end

  test "SHA256SUMS is only followed to GitHub's own hosts" do
    stub_request(:get, CompanionRelease::LATEST_URL).to_return(status: 200, body: @release.to_json)
    stub_request(:get, SUMS_URL).to_return(status: 302, headers: { "Location" => "https://evil.example/sums" })

    assert_match(/SHA256SUMS is at https:\/\/evil\.example, not GitHub/, CompanionRelease.status(@setting)[:error])

    release = @release.deep_dup
    release["assets"].find { |a| a["name"] == "SHA256SUMS" }["browser_download_url"] = "http://github.com/x/SHA256SUMS"
    stub_request(:get, CompanionRelease::LATEST_URL).to_return(status: 200, body: release.to_json)
    assert_match(/SHA256SUMS is at http:\/\/github\.com, not GitHub/, CompanionRelease.status(@setting)[:error])

    release["assets"].find { |a| a["name"] == "SHA256SUMS" }["browser_download_url"] = "https://exa mple.com/ x"
    stub_request(:get, CompanionRelease::LATEST_URL).to_return(status: 200, body: release.to_json)
    assert CompanionRelease.status(@setting)[:error].present?
  end

  test "a blank download the release can't fill is not called behind" do
    sums = @sums.lines.reject { |line| line.include?("windows-arm64") }.join
    stub_release(sums:)

    keys = CompanionRelease.status(@setting)[:behind].map { |item| item[:key] }

    assert_not_includes keys, "companion_windows_arm64"
    assert_includes keys, "companion_linux_arm64"
  end

  test "reads the version from a release path or an asset name" do
    assert_equal "v0.5.3", CompanionRelease.version_in("https://github.com/x/y/releases/download/v0.5.3/install-linux.sh")
    assert_equal "v0.6.1", CompanionRelease.version_in("https://example.com/souls-house-companion-v0.6.1-linux-amd64.tar.gz")
    assert_nil CompanionRelease.version_in("https://example.com/latest.zip")
    assert_nil CompanionRelease.version_in(nil)
  end

end
