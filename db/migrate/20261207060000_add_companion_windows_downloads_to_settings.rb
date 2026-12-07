# The companion's Windows downloads (jXDqyj): per-user, read-only, unsigned
# installers for x64 (amd64) and ARM64 from the companion's release workflow.
# Each is offered with a plain SmartScreen notice and its published sha256 once
# both address and sha256 are set (both or neither), and left blank in
# production until the release asset downloads without a GitHub login.
class AddCompanionWindowsDownloadsToSettings < ActiveRecord::Migration[8.1]

  def change
    add_column :settings, :companion_windows_amd64_download_url, :string, limit: 500
    add_column :settings, :companion_windows_amd64_download_sha256, :string, limit: 64
    add_column :settings, :companion_windows_arm64_download_url, :string, limit: 500
    add_column :settings, :companion_windows_arm64_download_sha256, :string, limit: 64
  end

end
