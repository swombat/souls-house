class ApplicationController < ActionController::Base

  include Pagy::Method

  include Authentication
  include AccountScoping
  include FeatureToggleable
  include RoomSelection
  include NativeApp
  # PaperTrail 17 no longer adds this callback itself.
  before_action :set_paper_trail_whodunnit

  rescue_from ActiveRecord::RecordNotFound, with: :record_not_found

  inertia_share flash: -> { flash.to_hash }
  inertia_share do
    if authenticated?
      {
        user: Current.user.as_json,
        account: current_account&.as_json,
        visual_tags: -> { current_account ? VisualTag.palette_with_usage_for(current_account, viewer: Current.user) : [] },
        rooms: -> { current_account ? navigation_rooms.map(&:as_json) : [] },
        main_room_name: -> { current_account&.main_room_label || Room::MAIN },
        current_room: -> { current_account ? selected_room_key : RoomSelection::MAIN },
        accounts: -> { Current.user.confirmed_accounts.map(&:as_json) },
        reply_attention: -> { ReplyExpectation.summary_for(Current.user, account: current_account, chat: @chat) },
        room_activity: -> { RoomActivity.summary_for(current_account) },
        room_chat_counts: -> { RoomChatCounts.summary_for(current_account, viewer: Current.user) },
        # nil unless the account hides quiet rooms; with reply_attention's rooms
        # it decides which rooms the menus leave out (RoomPins).
        room_pins: -> { RoomPins.summary_for(current_account, viewer: Current.user) },
        expired_subscriptions: -> { ExpiredProviderSubscriptions.summary_for(Current.user) },
        pending_invitations: -> { PendingInvitations.summary_for(Current.user) },
        theme_preference: Current.user&.theme || cookies[:theme],
        site_settings: shared_site_settings,
        billing_numbers: Billing.public_numbers,
        is_account_admin: current_account&.manageable_by?(Current.user) || false,
        # Site admin in an account they are not a confirmed member of: what they see
        # here, members' access aside, they see only as site admin (shown in red).
        viewing_as_site_admin: -> { viewing_as_site_admin? },
        # Every Admin:: page, whatever component it renders (notices/index too).
        site_admin_page: -> { site_admin_page? },
        token_thresholds: { amber: 100_000, red: 150_000, critical: 200_000 },
        # Which repositories chat commit badges are measured against (CommitBadges).
        commit_badges: -> { CommitBadges.config_for(current_account, Current.user) },
        # Site Admin pages only: whether production still follows master.
        deploy_alarm: -> { site_admin_page? ? DeployAlarm.payload : nil },
        # Site Admin pages only: resident turns stuck in state unknown (#1263).
        stuck_turns: -> { site_admin_page? ? ResidentTurn.stuck_payload : nil }
      }
    else
      {
        theme_preference: cookies[:theme],
        site_settings: shared_site_settings,
        billing_numbers: Billing.public_numbers
      }
    end
  end

  wrap_parameters false # Disable default wrapping of parameters in JSON requests (Helpful with Inertia js)

  private

  # The page as plain HTML beside Inertia's root, for readers that don't run
  # JavaScript (layouts/_plain_page, app/views/plain_pages/).
  def plain_page(name, **locals)
    @plain_page = { name:, locals: }
  end

  # The switcher's rooms: the active ones, plus an archived room while you are
  # in it (opened from Rooms settings, or a conversation that lives there), so
  # its name still shows. Archived rooms are never a destination (lib/rooms.js).
  def navigation_rooms
    rooms = current_account.rooms.to_a
    here = [ (selected_room.id if selected_room.is_a?(Room)), (@chat.room_id if @chat.is_a?(Chat)) ].compact
    rooms.select { |room| !room.archived? || here.include?(room.id) }
  end

  def viewing_as_site_admin?
    return false unless current_account && Current.user&.site_admin

    !current_account.memberships.confirmed.exists?(user: Current.user)
  end

  def site_admin_page?
    self.class.name.to_s.start_with?("Admin::") && Current.user&.is_site_admin?
  end

  # Who made a versioned change, as "User:12". A Proc, so it is read when the
  # version is written rather than when the callback runs.
  def user_for_paper_trail
    -> { ItemVersion.whodunnit_for(Current.user) }
  end

  def record_not_found
    if request.headers["X-Inertia"]
      # For Inertia requests, render a proper Inertia error response
      head :not_found
    else
      respond_to do |format|
        format.html { render file: "#{Rails.root}/public/404.html", status: :not_found, layout: false }
        format.json { render json: { error: "Record not found" }, status: :not_found }
        format.any { head :not_found }
      end
    end
  end

  def redirect_with_inertia_flash(type, message, path = nil)
    flash[type] = message
    redirect_to path || request.referer || root_path
  end

  # Centralized audit logging methods
  # Keep all AuditLog.create calls here so if audit logging principles change,
  # we only need to update in one place rather than hunting throughout the codebase

  def audit(action, auditable = nil, **data)
    return unless Current.user

    AuditLog.create!(
      user: Current.user,
      account: Current.account,
      action: action,
      auditable: auditable,
      data: data.presence,
      ip_address: request.remote_ip,
      user_agent: request.user_agent
    )
  end

  def audit_with_changes(action, record, **extra_data)
    return unless Current.user

    audit(action, record, **AuditLog.data_with_changes(record, **extra_data))
  end

  # Use this method only when logging actions for a user outside of an authenticated session
  # (e.g., password reset requests where the user isn't logged in)
  def audit_as(user, action, auditable = nil, **data)
    AuditLog.create!(
      user: user,
      account: user.personal_account,
      action: action,
      auditable: auditable,
      data: data.presence,
      ip_address: request.remote_ip,
      user_agent: request.user_agent
    )
  end

  def shared_site_settings
    settings = Setting.instance
    {
      site_name: settings.site_name,
      logo_url: settings.logo.attached? ? url_for(settings.logo) : nil,
      allow_signups: Setting.feature_enabled?(:signups) && settings.account_creation_allowed?,
      allow_account_creation: settings.account_creation_allowed?,
      allow_chats: Setting.feature_enabled?(:chats),
      allow_agents: Setting.feature_enabled?(:agents),
      ios_app_url: settings.ios_app_url,
      android_app_url: settings.android_app_url,
      companion_mac_download_url: settings.companion_mac_download_url,
      companion_mac_early_download_url: settings.companion_mac_early_download_url,
      companion_mac_early_download_sha256: settings.companion_mac_early_download_sha256,
      companion_linux_installer_download_url: settings.companion_linux_installer_download_url,
      companion_linux_installer_download_sha256: settings.companion_linux_installer_download_sha256,
      companion_linux_amd64_download_url: settings.companion_linux_amd64_download_url,
      companion_linux_amd64_download_sha256: settings.companion_linux_amd64_download_sha256,
      companion_linux_arm64_download_url: settings.companion_linux_arm64_download_url,
      companion_linux_arm64_download_sha256: settings.companion_linux_arm64_download_sha256,
      companion_windows_amd64_download_url: settings.companion_windows_amd64_download_url,
      companion_windows_amd64_download_sha256: settings.companion_windows_amd64_download_sha256,
      companion_windows_arm64_download_url: settings.companion_windows_arm64_download_url,
      companion_windows_arm64_download_sha256: settings.companion_windows_arm64_download_sha256
    }
  end

  def pagy_to_hash(pagy)
    return {} unless pagy

    {
      count: pagy.count,
      page: pagy.page,
      pages: pagy.pages,
      last: pagy.last,
      from: pagy.from,
      to: pagy.to,
      prev: pagy.previous,
      next: pagy.next,
      series: pagy.send(:series).map(&:to_s),
      per_page: pagy.limit.to_s
    }
  end

end
