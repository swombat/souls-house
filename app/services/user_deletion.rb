# A person deleting their own account (Settings → Delete my account). Apple
# asks for it in any app that lets people sign up; the terms already promise
# it. Daniel's direction (YMAqLY): a person's deletion never deletes a
# resident. Full GDPR erasure is a later piece.
#
# The User row stays as a tombstone (deleted_at), because messages, audit
# entries, billing changes and stone revisions point at it, and a resident's
# history with this person must stay whole. Everything that is theirs alone
# goes: email (replaced), password, profile names and avatar, sessions and
# app sign-ins, API keys, drafts, Oura, personal service connections, device
# streams, linked phone numbers and memberships.
#
# An account they were the last owner of, with nobody else confirmed in it,
# is orphaned: its residents are paused (never deleted, never disabled, since
# disabling an account deletes its servers), it is marked owner_deleted_at
# for the operator, and its Stripe subscriptions are cancelled after commit
# (UserDeletion::StopBillingJob). An account where other people remain needs
# its ownership handed over first; deletion refuses until it is.
class UserDeletion

  CONFIRMATION = "DELETE".freeze
  DELETED_EMAIL_DOMAIN = "deleted.invalid".freeze

  class Refused < StandardError; end

  Result = Data.define(:user_id, :email_address, :name, :orphaned_account_ids, :left_account_ids)

  attr_reader :user

  def initialize(user)
    @user = user
  end

  # Accounts the person is the last confirmed owner of while other confirmed
  # people remain: they have to hand these over before they can go.
  def blocking_accounts
    owned_accounts.select { |account| others_confirmed?(account) }
  end

  # Accounts that will be left with no one in them: their residents sleep.
  def orphaned_accounts
    owned_accounts.reject { |account| others_confirmed?(account) }
  end

  def call!(password:, confirmation:)
    raise Refused, "This account has already been deleted." if user.deleted?
    raise Refused, "Your password is incorrect." unless user.authenticate(password.to_s)
    raise Refused, "Type #{CONFIRMATION} to confirm." unless confirmation.to_s.strip == CONFIRMATION

    result = nil
    User.transaction do
      user.lock!
      raise Refused, "This account has already been deleted." if user.deleted?
      # Every account they are in, locked in a stable order, before deciding
      # who remains: two co-owners deleting at once serialise here, and an
      # invitation accepted meanwhile (Membership#confirm! takes the same
      # lock) lands either before the decision or not at all.
      Account.where(id: user.memberships.select(:account_id)).order(:id).lock.to_a
      @owned_accounts = nil
      if (blocking = blocking_accounts).any?
        raise Refused, "You are the last owner of #{blocking.map(&:name).to_sentence}, which other people still use. " \
                       "Transfer ownership first, then delete your account."
      end

      orphaned = orphaned_accounts
      result = Result.new(user_id: user.id, email_address: user.email_address, name: user.full_name,
        orphaned_account_ids: orphaned.map(&:id),
        left_account_ids: user.memberships.where.not(account_id: orphaned.map(&:id)).pluck(:account_id))

      orphaned.each { |account| orphan!(account) }
      leave_accounts!(orphaned)
      remove_personal_data!
      tombstone!
    end

    after_commit(result)
    result
  end

  private

  def owned_accounts
    @owned_accounts ||= Account.where(id: user.memberships.owners.confirmed.select(:account_id))
      .select { |account| account.memberships.owners.confirmed.where.not(user_id: user.id).none? }
  end

  def others_confirmed?(account)
    account.memberships.confirmed.where.not(user_id: user.id).exists?
  end

  # Kept whole: residents, homes, memory, backups. Paused so nothing wakes
  # them; billing stops after commit and a paid resident then sleeps
  # (Billing::SleepJob stops its container, never removes it).
  def orphan!(account)
    now = Time.current
    account.agents.where(paused: false).update_all(paused: true, updated_at: now)
    account.memberships.where.not(user_id: user.id).where(confirmed_at: nil).find_each do |invitation|
      invitation.skip_owner_check = true
      invitation.destroy!
    end
    account.update_columns(owner_deleted_at: now, updated_at: now)
  end

  # Each membership goes through its own callbacks, so departing-member
  # cleanup runs: account API keys revoked, personal connections revoked,
  # ownership transfers they started cancelled.
  def leave_accounts!(orphaned)
    user.memberships.includes(:account).find_each do |membership|
      # A pending invitation (even as owner) is not ownership: it goes
      # without the last-owner guard, and the inviter's account is untouched.
      membership.skip_owner_check = membership.confirmed_at.nil? || orphaned.include?(membership.account)
      membership.destroy!
    end
  end

  def remove_personal_data!
    user.end_sessions_after_password_change!(keep: nil)
    Doorkeeper::AccessToken.where(resource_owner_id: user.id, revoked_at: nil).update_all(revoked_at: Time.current)
    # Personal keys only: a hosted resident's outbound key is its own, and
    # agents.outbound_api_key_id points at it.
    user.api_keys.where(agent_id: nil).where.not(id: Agent.where.not(outbound_api_key_id: nil).select(:outbound_api_key_id)).destroy_all
    user.conversation_drafts.destroy_all
    user.oura_integration&.destroy!
    user.device_streams.destroy_all
    user.phone_calls.destroy_all
    user.linked_phone_numbers.destroy_all
    user.service_authorization_attempts.destroy_all
    user.account_exports.destroy_all
    user.account_imports.destroy_all
    ServiceConnection.personal.where(connected_by_user_id: user.id).where.not(status: "revoked")
      .find_each(&:disable_for_member_departure!)
    ServiceConnection.personal.where(connected_by_user_id: user.id).update_all(credential_payload: nil)
    # Direct Telegram threads: blocked and their username cleared, so no
    # resident can send to them; ProcessTelegramUpdateJob ignores a deleted
    # person's messages. The threads' history stays, like their messages.
    TelegramSubscription.direct.where(user_id: user.id).find_each do |subscription|
      subscription.update!(blocked: true, telegram_username: nil)
    end
    # Their paired phones and pockets (a desktop serves the account's
    # residents and stays), and grants they made that nobody redeemed.
    CompanionDevice.where(revoked_at: nil, companion_enrollment_grant: CompanionEnrollmentGrant.where(created_by_user_id: user.id, kind: %w[phone pocket]))
      .find_each { |device| device.revoke!(actor: user) }
    CompanionEnrollmentGrant.where(created_by_user_id: user.id, consumed_at: nil).where("expires_at > ?", Time.current)
      .update_all(expires_at: Time.current)
    if (profile = user.profile)
      @profile_to_purge = profile.id # after commit, so a rollback purges nothing
      # Through save, not update_columns: the name callbacks refresh the
      # directory, voice and integration projections that cache it.
      # (Unvalidated: a confirmed person's profile requires names.)
      profile.assign_attributes(first_name: nil, last_name: nil, timezone: nil, chat_colour: nil, theme_hue: nil,
        theme: "system", preferences: {})
      profile.save!(validate: false)
    end
  end

  def tombstone!
    user.update_columns(
      email_address: "deleted-user-#{user.id}@#{DELETED_EMAIL_DOMAIN}",
      password_digest: nil, password_reset_token: nil, password_reset_sent_at: nil,
      default_account_id: nil, is_site_admin: false, deleted_at: Time.current, updated_at: Time.current
    )
  end

  def after_commit(result)
    if @profile_to_purge && (profile = Profile.find_by(id: @profile_to_purge))
      profile.avatar.purge_later if profile.avatar.attached?
      profile.retired_avatars.each(&:purge_later)
    end
    result.orphaned_account_ids.each { |account_id| StopBillingJob.perform_later(account_id) }
    User.site_admins.each { |admin| OperatorMailer.user_deleted(admin, result.to_h).deliver_later }
  end

end
