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

  def self.digest_token(raw_token)
    Digest::SHA256.hexdigest(raw_token.to_s)
  end

  def self.find_by_token(raw_token)
    return nil if raw_token.blank?

    find_by(token_digest: digest_token(raw_token))
  end

  def self.issue!(account:, initiated_by:, recipient_email:)
    normalized_email = recipient_email.to_s.strip.downcase
    raw_token = nil
    transfer = nil

    account.with_lock do
      raise Error, "Only an account owner can transfer ownership" unless account.owned_by?(initiated_by)
      raise Error, "Enter a valid email address" unless normalized_email.match?(URI::MailTo::EMAIL_REGEXP)
      if normalized_email == initiated_by.email_address.to_s.strip.downcase
        raise Error, "You already own this account"
      end

      now = Time.current
      account.account_ownership_transfers.active.update_all(cancelled_at: now, updated_at: now)

      raw_token = SecureRandom.urlsafe_base64(32)
      transfer = account.account_ownership_transfers.create!(
        initiated_by_user: initiated_by,
        recipient_email: normalized_email,
        token_digest: digest_token(raw_token),
        expires_at: EXPIRES_IN.from_now
      )
    end

    AccountMailer.ownership_transfer(transfer, raw_token).deliver_later
    transfer.define_singleton_method(:raw_token) { raw_token }
    transfer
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
    raw_token = nil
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

      raw_token = SecureRandom.urlsafe_base64(32)
      update!(
        token_digest: self.class.digest_token(raw_token),
        expires_at: EXPIRES_IN.from_now
      )
    end

    if sender_no_longer_owner
      raise Error, "The owner who started this transfer is no longer an owner; start a new transfer instead"
    end

    AccountMailer.ownership_transfer(self, raw_token).deliver_later
    define_singleton_method(:raw_token) { raw_token }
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

  def accept!(recipient:, token:)
    sender_no_longer_owner = false

    account.with_lock do
      reload
      presented_digest = self.class.digest_token(token)
      unless token.present? && ActiveSupport::SecurityUtils.secure_compare(token_digest, presented_digest)
        raise Error, "This ownership transfer link is no longer valid"
      end
      raise Error, "This ownership transfer has already been accepted" if accepted_at.present?
      raise Error, "This ownership transfer has been cancelled" if cancelled_at.present?
      raise Error, "This ownership transfer has expired" if expired?
      raise Error, "Sign in with #{recipient_email} to accept this ownership transfer" unless recipient.present?
      raise Error, "Confirm your email address before accepting ownership" unless recipient.confirmed?
      unless recipient.email_address.to_s.strip.downcase == recipient_email
        raise Error, "This ownership transfer was sent to #{recipient_email}"
      end
      raise Error, "You cannot transfer ownership to yourself" if recipient.id == initiated_by_user_id

      sender_membership = account.memberships.confirmed.owners.find_by(user_id: initiated_by_user_id)
      unless sender_membership
        update!(cancelled_at: Time.current)
        sender_no_longer_owner = true
        next
      end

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

end
