# Single-use, expiring offer to hand over ownership of an account and leave it
# in one atomic transaction. Works on 1-seat accounts (personal and Companions)
# as well as multi-member team accounts without granting access or consuming a
# seat while pending.
class AccountOwnershipTransfer < ApplicationRecord

  include ObfuscatesId

  EXPIRES_IN = 7.days

  class Error < StandardError; end

  belongs_to :account
  belongs_to :initiated_by_user, class_name: "User"
  belongs_to :accepted_by_user, class_name: "User", optional: true

  normalizes :recipient_email, with: ->(email) { email.to_s.strip.downcase }

  validates :recipient_email, presence: true, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :token_digest, presence: true, uniqueness: true
  validates :expires_at, presence: true

  scope :active, -> { where(accepted_at: nil, cancelled_at: nil) }
  scope :pending, -> { active.where("expires_at > ?", Time.current) }

  # Signed token bound to the row's current generation secret (`token_digest`)
  # so mail jobs only pass the transfer GlobalID (never a raw secret in job
  # arguments or logs) and resending rotates `token_digest` to invalidate old links.
  generates_token_for :ownership_transfer, expires_in: EXPIRES_IN do
    token_digest
  end

  def self.digest_token(raw_token)
    Digest::SHA256.hexdigest(raw_token.to_s)
  end

  def self.find_by_token(raw_token)
    return nil if raw_token.blank?

    find_by_token_for(:ownership_transfer, raw_token)
  end

  def self.issue!(account:, initiated_by:, recipient_email:)
    normalized_email = recipient_email.to_s.strip.downcase
    transfer = nil

    account.with_lock do
      raise Error, "Only an account owner can transfer ownership" unless account.owned_by?(initiated_by)
      raise Error, "Enter a valid email address" unless normalized_email.match?(URI::MailTo::EMAIL_REGEXP)
      if normalized_email == initiated_by.email_address.to_s.strip.downcase
        raise Error, "You already own this account"
      end

      now = Time.current
      account.account_ownership_transfers.active.update_all(cancelled_at: now, updated_at: now)

      transfer = account.account_ownership_transfers.create!(
        initiated_by_user: initiated_by,
        recipient_email: normalized_email,
        token_digest: SecureRandom.hex(32),
        expires_at: EXPIRES_IN.from_now
      )
    end

    AccountMailer.ownership_transfer(transfer).deliver_later
    transfer
  end

  def token_for_url
    generate_token_for(:ownership_transfer)
  end
  alias_method :raw_token, :token_for_url

  # Non-secret identifier for the exact offer and token generation rendered on
  # the confirmation page, so setup and accept fail closed if another offer or
  # a newer link was opened in the same browser session.
  def offer_version
    Digest::SHA256.hexdigest("ownership-transfer-version:#{id}:#{token_digest}")[0, 24]
  end

  def matches_offer_binding?(offer_id:, offer_version:)
    return false if offer_id.blank? || offer_version.blank?
    return false unless to_param == offer_id.to_s

    ActiveSupport::SecurityUtils.secure_compare(self.offer_version, offer_version.to_s)
  end

  def active?
    accepted_at.nil? && cancelled_at.nil?
  end

  def expired?
    expires_at <= Time.current
  end

  def pending?
    active? && !expired?
  end

  def status
    if accepted_at.present?
      "accepted"
    elsif cancelled_at.present?
      "cancelled"
    elsif expired?
      "expired"
    else
      "pending"
    end
  end

  def recipient_matches?(user)
    user.present? && user.confirmed? && user.email_address.to_s.strip.downcase == recipient_email
  end

  def resend!(by:)
    sender_no_longer_owner = false

    account.with_lock do
      reload
      raise Error, "Only an account owner can resend an ownership transfer" unless account.owned_by?(by)
      raise Error, "This ownership transfer is no longer active" unless active?

      unless account.owned_by?(initiated_by_user)
        update!(cancelled_at: Time.current)
        sender_no_longer_owner = true
        next
      end

      update!(
        token_digest: SecureRandom.hex(32),
        expires_at: EXPIRES_IN.from_now
      )
    end

    if sender_no_longer_owner
      raise Error, "The owner who started this transfer is no longer an owner; start a new transfer instead"
    end

    AccountMailer.ownership_transfer(self).deliver_later
    self
  end

  def cancel!(by:)
    account.with_lock do
      reload
      raise Error, "Only an account owner can cancel an ownership transfer" unless account.owned_by?(by)
      raise Error, "This ownership transfer is no longer active" unless active?

      update!(cancelled_at: Time.current)
    end

    self
  end

  def accept!(recipient:, token:, offer_id: nil, offer_version: nil)
    sender_no_longer_owner = false

    account.with_lock do
      sender_membership = validate_locked_offer!(token, offer_id: offer_id, offer_version: offer_version)
      unless sender_membership
        sender_no_longer_owner = true
        next
      end
      raise Error, "Sign in with #{recipient_email} to accept this ownership transfer" unless recipient.present?
      raise Error, "Confirm your email address before accepting ownership" unless recipient.confirmed?
      unless recipient.email_address.to_s.strip.downcase == recipient_email
        raise Error, "This ownership transfer was sent to #{recipient_email}"
      end
      raise Error, "You cannot transfer ownership to yourself" if recipient.id == initiated_by_user_id

      rename_default_personal_account = account.personal? && account.default_personal_name_for?(initiated_by_user)

      # Consume the offer before destroying the sender's membership so the
      # departure sweep's pending-transfer cleanup leaves this record accepted.
      update!(accepted_at: Time.current, accepted_by_user: recipient)

      existing_membership = account.memberships.find_by(user_id: recipient.id)
      if existing_membership
        existing_membership.role = "owner"
        existing_membership.confirmed_at ||= Time.current
        existing_membership.replacing_membership_id = sender_membership.id
        existing_membership.save!
      else
        new_membership = account.memberships.build(
          user: recipient,
          role: "owner",
          skip_confirmation: true
        )
        new_membership.replacing_membership_id = sender_membership.id
        new_membership.save!
      end

      sender_membership.destroy!

      if rename_default_personal_account
        account.update!(name: "#{recipient.email_address}'s Account")
      end
    end

    if sender_no_longer_owner
      raise Error, "The person who started this transfer is no longer an owner of this account"
    end

    self
  end

  # Create or verify the recipient's login under the same account lock used for
  # acceptance so cancelled, replaced, or no-longer-authorized offers can never
  # authorize password setup, email confirmation, or session creation. Keeps
  # credential setup separate from ownership acceptance.
  def setup_recipient!(token:, current_user: nil, password: nil, password_confirmation: nil, first_name: nil, last_name: nil, offer_id: nil, offer_version: nil)
    sender_no_longer_owner = false
    outcome = nil

    account.with_lock do
      sender_membership = validate_locked_offer!(token, offer_id: offer_id, offer_version: offer_version)
      unless sender_membership
        sender_no_longer_owner = true
        next
      end

      user = User.lock.find_by(email_address: recipient_email)

      if user&.password_digest?
        if current_user.present? && current_user.id == user.id && !user.confirmed? && user.id != initiated_by_user_id
          user.update!(email_confirmed_at: Time.current)
          outcome = { status: :confirmed, user: user }
        else
          outcome = { status: :existing_login, user: user }
        end
        next
      end

      if user.nil? && !Setting.feature_enabled?(:signups)
        raise Error, "New signups are currently closed on this house."
      end

      if password.blank?
        raise Error, "Password can't be blank."
      end

      if user.present? && user.id == initiated_by_user_id
        raise Error, "You cannot transfer ownership to yourself"
      end

      user ||= User.new(email_address: recipient_email, skip_initial_personal_account: true)
      user.skip_initial_personal_account = true
      user.password = password
      user.password_confirmation = password_confirmation

      user.save!
      user.update!(email_confirmed_at: Time.current) unless user.confirmed?
      user.profile.update!(first_name: first_name, last_name: last_name)

      outcome = { status: :created, user: user }
    end

    if sender_no_longer_owner
      raise Error, "The person who started this transfer is no longer an owner of this account"
    end

    outcome
  rescue ActiveRecord::RecordNotUnique
    { status: :existing_login, user: User.find_by(email_address: recipient_email) }
  end

  def summary_json
    {
      id: to_param,
      recipient_email: recipient_email,
      status: status,
      expires_at: expires_at.iso8601,
      created_at: created_at.iso8601,
      initiated_by: {
        id: initiated_by_user.id,
        name: initiated_by_user.display_name,
        email_address: initiated_by_user.email_address
      }
    }
  end

  private

  def validate_locked_offer!(token, offer_id: nil, offer_version: nil)
    reload
    matched = token.present? ? self.class.find_by_token_for(:ownership_transfer, token) : nil
    unless matched&.id == id
      raise Error, "This ownership transfer link is no longer valid"
    end
    if !offer_id.nil? || !offer_version.nil?
      unless matches_offer_binding?(offer_id: offer_id, offer_version: offer_version)
        raise Error, "The ownership transfer you were viewing is out of date. Please review the current offer before confirming."
      end
    end
    raise Error, "This ownership transfer has already been accepted" if accepted_at.present?
    raise Error, "This ownership transfer has been cancelled" if cancelled_at.present?
    raise Error, "This ownership transfer has expired" if expired?

    sender_membership = account.memberships.confirmed.owners.find_by(user_id: initiated_by_user_id)
    unless sender_membership
      update!(cancelled_at: Time.current)
      return nil
    end

    sender_membership
  end

end
