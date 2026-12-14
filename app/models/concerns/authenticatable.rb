# app/models/concerns/authenticatable.rb
module Authenticatable

  extend ActiveSupport::Concern

  # The one password length rule. Forms read it from here so the hint the
  # user sees and the validation that runs cannot drift apart again.
  PASSWORD_LENGTH = 8..72

  included do
    has_secure_password validations: false
    has_many :sessions, dependent: :destroy

    generates_token_for :password_reset, expires_in: 2.hours do
      password_salt&.last(10)
    end

    # Password validations: whenever a password is being set. Invited users
    # with no password yet set nothing, so they pass until they choose one.
    validates :password, confirmation: true, length: { in: PASSWORD_LENGTH },
                        if: :password_digest_changed?
  end

  def send_password_reset
    update_columns(password_reset_token: nil, password_reset_sent_at: Time.current)
    PasswordsMailer.reset(self).deliver_later
  end

  def password_reset_token_for_url
    return unless password_reset_sent_at.present?

    generate_token_for(:password_reset)
  end

  def password_reset_expired?
    return true unless password_reset_sent_at
    password_reset_sent_at < 2.hours.ago
  end

  def clear_password_reset_token!
    update_columns(password_reset_token: nil, password_reset_sent_at: nil)
  end

  # A new password ends what the old one let in. A reset (keep: nil) ends
  # every web session and every app session; a change from a signed-in
  # browser keeps only that browser's Session. Unredeemed authorization codes
  # go first, so an app sign-in already halfway through can't mint an
  # AppSession after the sweep. Every access token belongs to an AppSession,
  # so revoking those revokes the tokens. Companion devices and phone
  # enrolments are paired, not signed in, and are left alone.
  def end_sessions_after_password_change!(keep: nil)
    now = Time.current
    Doorkeeper::AccessGrant.where(resource_owner_id: id, revoked_at: nil).update_all(revoked_at: now)
    sessions.where.not(id: keep&.id).delete_all
    AppSession.live.where(user: self).find_each { |app_session| app_session.revoke!(:user_revoked) }
    ActiveRecord.after_all_transactions_commit { disconnect_browser_cable(reconnect: keep.present?) }
  end

  # The cable checks the Session row only when it connects, so a deleted row
  # leaves an open tab streaming until it is told to go. Browser connections
  # are identified by the user alone; with reconnect the kept browser comes
  # back on its cookie and the others are refused.
  def disconnect_browser_cable(reconnect:)
    ActionCable.server.remote_connections.where(current_user: self, current_app_session: nil,
      current_companion_device: nil).disconnect(reconnect: reconnect)
  rescue StandardError => error
    Rails.logger.warn("browser cable disconnect failed for user #{id}: #{error.class}")
  end
  private :disconnect_browser_cable

  def can_login?
    confirmed? && password_digest? && deleted_at.nil?
  end

  # Check if user was created via invitation and hasn't set up their account yet
  # These users don't require a password until they confirm their account
  def created_via_invitation?
    memberships.any?(&:invitation?) && !confirmed?
  end

end
