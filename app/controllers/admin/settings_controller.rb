class Admin::SettingsController < ApplicationController

  skip_before_action :set_current_account
  before_action :require_site_admin

  def show
    render inertia: "admin/settings", props: {
      setting: Setting.instance.as_json.merge(
        logo_url: Setting.instance.logo.attached? ? url_for(Setting.instance.logo) : nil
      ),
      follow_through_residents: -> { follow_through_residents },
      site_announcement_residents: -> { site_announcement_residents },
      backup_never_removed_residents: -> { backup_never_removed_residents },
      stalled_sweep_accounts: -> { stalled_sweep_accounts },
      vm_births: -> { Agents::VmBirthPolicy.current.as_json },
      spare_servers: -> { SpareServers.new.status },
      billing: -> { billing_status },
      field_ocr: -> { FieldOcr.status_json },
      local_transcription: -> { { configured: LocalTranscription.configured? } },
      field_tweets: -> { FieldTweets.status_json }
    }
  end

  def update
    setting = Setting.instance

    setting.retire_logo! if params[:setting]&.[](:remove_logo)

    resuming_tweets = params[:setting]&.[](:field_tweets_resume_house).to_s == "true" && setting.field_tweets_house_halted_at.present?
    if resuming_tweets
      setting.assign_attributes(field_tweets_house_halted_at: nil, field_tweets_house_halt_reason: nil,
        field_tweets_house_halt_status: nil, field_tweets_house_halt_alerted_user_ids: [])
    end

    saved = Setting.transaction do
      setting.update(setting_params).tap do |ok|
        update_follow_through_residents if ok && params[:setting]&.key?(:follow_through_resident_ids)
        update_site_announcement_residents if ok && params[:setting]&.key?(:site_announcement_resident_ids)
        update_backup_never_removed_residents if ok && params[:setting]&.key?(:backup_never_removed_resident_ids)
        update_stalled_sweep_accounts if ok && params[:setting]&.key?(:stalled_sweep_account_ids)
      end
    end

    if saved
      # Cards that waited for the halt are fetched now, not at the next sweep.
      FieldTweets.requeue_parked_cards! if resuming_tweets
      audit_with_changes("update_settings", setting, **@follow_through_changes.to_h, **@site_announcement_changes.to_h,
        **@stalled_sweep_changes.to_h, **@backup_never_removed_changes.to_h)
      redirect_to admin_settings_path, notice: "Settings updated"
    else
      redirect_to admin_settings_path, inertia: { errors: setting.errors.to_hash }
    end
  end

  # What the latest published companion release would fill in the Companion
  # download card, and which offered downloads are behind it. Read-only: the
  # card fills the form and the admin saves.
  def companion_release
    render json: CompanionRelease.status
  end

  private

  def billing_status
    {
      accounts_required: Account.where(billing_required: true).count,
      payment_open: Billing.configured?,
      configured: Billing.configured?,
      test_mode: Billing.test_mode?,
      free_trial_enabled: Setting.instance.free_trial_enabled?,
      # What used to reach only Honeybadger (#619): a Stripe event the house
      # couldn't apply, and a paid at-cost subscription on an account with no
      # grant (docs/proposals/2026-10-28-billing-codes-at-cost.md).
      stripe_events_failed: StripeEvent.where(status: "failed", updated_at: 7.days.ago..).count,
      stripe_events_last_error: StripeEvent.where(status: "failed").order(updated_at: :desc).pick(:last_error),
      # Distinct subscriptions: every sync of one writes a row.
      ungranted_subscriptions: AuditLog.where(action: "billing_rate_without_grant", created_at: 30.days.ago..)
        .distinct.count(Arel.sql("data->>'stripe_subscription_id'")),
      portal: Billing.configured? ? Billing::PortalCheck.call : nil
    }
  end

  def setting_params
    params.require(:setting).permit(
      :site_name,
      :contact_email,
      :allow_signups,
      :max_accounts,
      :allow_chats,
      :allow_agents,
      :show_usage_in_chat,
      :safeguard_conversations_enabled,
      :phone_calls_enabled,
      :follow_through_scope,
      :reflexes_scope,
      :voice_mode_scope,
      :speech_engine_scope,
      :companion_mac_download_url,
      :companion_mac_early_download_url,
      :companion_mac_early_download_sha256,
      :companion_linux_installer_download_url,
      :companion_linux_installer_download_sha256,
      :companion_linux_amd64_download_url,
      :companion_linux_amd64_download_sha256,
      :companion_linux_arm64_download_url,
      :companion_linux_arm64_download_sha256,
      :companion_windows_amd64_download_url,
      :companion_windows_amd64_download_sha256,
      :companion_windows_arm64_download_url,
      :companion_windows_arm64_download_sha256,
      :ios_app_url,
      :charter_operators,
      :android_app_url,
      :stalled_sweep_minutes,
      :stalled_sweep_wake,
      :new_residents_on_vm,
      :vm_resident_limit,
      :spare_server_limit,
      :spare_cx23_target,
      :spare_cx33_target,
      :spare_cx43_target,
      :billing_enabled,
      :free_trial_enabled,
      :paid_fallback_enabled,
      :resident_witness_enabled,
      :field_ocr_enabled,
      :local_transcription_enabled,
      :field_ocr_daily_usd_ceiling,
      :field_tweets_enabled,
      :field_tweets_site_monthly_usd_ceiling,
      :field_tweets_account_monthly_usd_ceiling,
      :field_tweets_partners_monthly_usd_ceiling,
      :field_tweets_colleagues_monthly_usd_ceiling,
      :field_tweets_daily_import_cap,
      :field_tweets_poll_minutes,
      :logo
    )
  end

  # Every active resident, so the admin can pick who the follow-through check
  # covers when it is set to "selected".
  def follow_through_residents
    Agent.active.includes(:account).sort_by { |a| [ a.account&.name.to_s.downcase, a.name.to_s.downcase ] }.map do |agent|
      {
        id: agent.to_param,
        name: agent.name,
        account: agent.account&.name,
        icon: agent.icon,
        avatar_url: agent.avatar_url,
        colour: agent.colour,
        paused: agent.paused?,
        follow_through: agent.follow_through?
      }
    end
  end

  # The form sends the full list of picked residents; anyone not in it is off.
  def update_follow_through_residents
    picked = Array(params[:setting][:follow_through_resident_ids]).compact_blank.filter_map do |param|
      Agent.find_by_obfuscated_id(param)&.id
    rescue StandardError
      nil
    end
    turned_on = Agent.active.where(id: picked, follow_through: false).pluck(:id)
    turned_off = Agent.active.where(follow_through: true).where.not(id: picked).pluck(:id)
    Agent.where(id: turned_on).update_all(follow_through: true, updated_at: Time.current)
    Agent.where(id: turned_off).update_all(follow_through: false, updated_at: Time.current)
    @follow_through_changes = {
      follow_through_on: Agent.where(id: turned_on).map(&:to_param),
      follow_through_off: Agent.where(id: turned_off).map(&:to_param)
    }.compact_blank
  end

  # Every active resident, each with its site-announcement switch (jmmlAj).
  def site_announcement_residents
    Agent.active.includes(:account).sort_by { |a| [ a.account&.name.to_s.downcase, a.name.to_s.downcase ] }.map do |agent|
      {
        id: agent.to_param,
        name: agent.name,
        account: agent.account&.name,
        icon: agent.icon,
        avatar_url: agent.avatar_url,
        colour: agent.colour,
        paused: agent.paused?,
        can_post_site_announcements: agent.can_post_site_announcements?
      }
    end
  end

  # The form sends the full list of switched-on residents; anyone not in it is
  # off, including an inactive resident that still had the switch.
  def update_site_announcement_residents
    picked = Array(params[:setting][:site_announcement_resident_ids]).compact_blank.filter_map do |param|
      Agent.find_by_obfuscated_id(param)&.id
    rescue StandardError
      nil
    end
    turned_on = Agent.active.where(id: picked, can_post_site_announcements: false).pluck(:id)
    turned_off = Agent.where(can_post_site_announcements: true).where.not(id: picked).pluck(:id)
    Agent.where(id: turned_on).update_all(can_post_site_announcements: true, updated_at: Time.current)
    Agent.where(id: turned_off).update_all(can_post_site_announcements: false, updated_at: Time.current)
    @site_announcement_changes = {
      site_announcements_on: Agent.where(id: turned_on).map(&:to_param),
      site_announcements_off: Agent.where(id: turned_off).map(&:to_param)
    }.compact_blank
  end

  # Every resident that is not archived, each with whether the house never
  # removes its backups (agents.backup_never_removed; Backup::Fit).
  def backup_never_removed_residents
    Agent.active.includes(:account).sort_by { |a| [ a.account&.name.to_s.downcase, a.name.to_s.downcase ] }.map do |agent|
      {
        id: agent.to_param,
        name: agent.name,
        account: agent.account&.name,
        icon: agent.icon,
        avatar_url: agent.avatar_url,
        colour: agent.colour,
        paused: agent.paused?,
        backup_never_removed: agent.backup_never_removed?
      }
    end
  end

  # The form sends the full list of picked residents among those the page
  # shows (Agent.active); one of those left out is off. A resident the page
  # does not show keeps its mark: saving the settings for any other reason
  # must not take away its protection.
  def update_backup_never_removed_residents
    picked = Array(params[:setting][:backup_never_removed_resident_ids]).compact_blank.filter_map do |param|
      Agent.find_by_obfuscated_id(param)&.id
    rescue StandardError
      nil
    end
    turned_on = Agent.active.where(id: picked, backup_never_removed: false).pluck(:id)
    turned_off = Agent.active.where(backup_never_removed: true).where.not(id: picked).pluck(:id)
    Agent.where(id: turned_on).update_all(backup_never_removed: true, updated_at: Time.current)
    Agent.where(id: turned_off).update_all(backup_never_removed: false, updated_at: Time.current)
    @backup_never_removed_changes = {
      backup_never_removed_on: Agent.where(id: turned_on).map(&:to_param),
      backup_never_removed_off: Agent.where(id: turned_off).map(&:to_param)
    }.compact_blank
  end

  # Accounts the stalled-thread sweeper may read. Each opts in separately; the
  # site interval alone sweeps nothing.
  def stalled_sweep_accounts
    Account.order(:name).map do |account|
      { id: account.to_param, name: account.name, enabled: account.stalled_sweep_enabled?, disabled: account.disabled? }
    end
  end

  # The form sends the full list of opted-in accounts; any not in it is off.
  def update_stalled_sweep_accounts
    picked = Array(params[:setting][:stalled_sweep_account_ids]).compact_blank.filter_map do |param|
      Account.find_by_obfuscated_id(param)&.id
    rescue StandardError
      nil
    end
    turned_on = Account.where(id: picked, stalled_sweep_enabled: false).pluck(:id)
    turned_off = Account.where(stalled_sweep_enabled: true).where.not(id: picked).pluck(:id)
    Account.where(id: turned_on).update_all(stalled_sweep_enabled: true, updated_at: Time.current)
    Account.where(id: turned_off).update_all(stalled_sweep_enabled: false, updated_at: Time.current)
    @stalled_sweep_changes = {
      stalled_sweep_on: Account.where(id: turned_on).map(&:to_param),
      stalled_sweep_off: Account.where(id: turned_off).map(&:to_param)
    }.compact_blank
  end

  def require_site_admin
    redirect_to root_path unless Current.user&.is_site_admin?
  end

end
