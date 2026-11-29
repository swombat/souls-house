# A foreground request from a resident asking a phone's owner for a photo in
# one conversation (eVwpdj, Mira JXkpRr).
#
# Lifecycle: pending -> shown (phone acknowledges displaying the prompt) ->
# completed | declined | cancelled | expired. Unlike desktop CompanionOperations,
# a phone photo request survives brief mobile socket drops (e.g. opening the
# native camera) until its deadline, explicit decline/send, or revocation.
#
# Publication gate: publish_photo! re-checks device status, credential digest,
# expiry, owner visibility, resident seating, and the exact (resident, "photo",
# conversation) grant under the device lock before writing any message or
# attachment.
class PhonePhotoRequest < ApplicationRecord

  include ObfuscatesId

  ACTIVE_STATES = %w[pending shown].freeze
  STATES = %w[pending shown completed declined cancelled expired].freeze
  DEFAULT_TIMEOUT = 120
  MIN_TIMEOUT = 15
  MAX_TIMEOUT = 300
  MAX_REASON_LENGTH = 240
  MAX_PHOTO_BYTES = 10.megabytes
  PHOTO_TYPES = %w[image/jpeg image/png image/webp].freeze

  class Refused < StandardError

    attr_reader :code, :status

    def initialize(code, status)
      @code = code
      @status = status
      super(code)
    end

  end

  belongs_to :account
  belongs_to :companion_device
  belongs_to :agent
  belongs_to :chat
  belongs_to :message, optional: true

  validates :state, inclusion: { in: STATES }
  validates :grant_revision, numericality: { only_integer: true, greater_than: 0 }
  validates :deadline, presence: true

  def self.start!(device:, agent:, chat:, reason: nil, timeout_seconds: DEFAULT_TIMEOUT)
    unless reason.nil? || (reason.is_a?(String) && reason.strip.length <= MAX_REASON_LENGTH && !reason.match?(/[[:cntrl:]]/))
      raise Refused.new("invalid_reason", :unprocessable_entity)
    end
    unless timeout_seconds.is_a?(Integer) && timeout_seconds.between?(MIN_TIMEOUT, MAX_TIMEOUT)
      raise Refused.new("invalid_timeout", :unprocessable_entity)
    end

    device.with_lock do
      device.reload
      where(companion_device: device, state: ACTIVE_STATES).where(deadline: ..Time.current)
        .update_all(state: "expired", completed_at: Time.current)

      raise Refused.new("not_phone", :forbidden) unless device.phone?
      raise Refused.new("paused", :conflict) if device.paused?
      # Foreground-only for this cut: no fresh connection -> phone unavailable.
      raise Refused.new("phone_unavailable", :conflict) unless device.active? && device.connection_epoch.present?
      raise Refused.new("grant_denied", :forbidden) unless device.phone_grant_allowed?(agent: agent, action: "photo", chat: chat)
      raise Refused.new("phone_busy", :conflict) if where(companion_device: device, state: ACTIVE_STATES).exists?

      request = create!(account: device.account, companion_device: device, agent: agent, chat: chat,
        grant_revision: device.grant_revision, state: "pending", reason: reason&.strip.presence,
        deadline: timeout_seconds.seconds.from_now)
      AuditLog.create!(account: device.account, auditable: request, action: "companion.phone.photo_requested",
        data: { request_id: request.obfuscated_id, device_id: device.obfuscated_id, agent_id: agent.to_param,
          chat_id: chat.to_param, grant_revision: request.grant_revision })
      request_id = request.obfuscated_id
      ActiveRecord.after_all_transactions_commit do
        CompanionChannel.broadcast_to(device, { type: "phone_photo_request", request_id: request_id })
      end
      request
    end
  end

  def active?
    ACTIVE_STATES.include?(state) && deadline > Time.current
  end

  # Live consent check where a photo request leaves Rails (both initial
  # delivery in CompanionChannel#relay and reconnect in #subscribed).
  def deliverable_on?(device)
    return false unless device&.phone? && device.active?
    return false unless companion_device_id == device.id
    return false unless ACTIVE_STATES.include?(state) && deadline > Time.current
    return false unless device.phone_grant_allowed?(agent: agent, action: "photo", chat: chat)

    true
  end

  # Conditional atomic transition so unlocked resident polling can never
  # overwrite a concurrent terminal state (completed, declined, cancelled).
  def expire_if_past!
    return unless ACTIVE_STATES.include?(state) && deadline <= Time.current

    updated = self.class.where(id: id, state: ACTIVE_STATES).where(deadline: ..Time.current)
      .update_all(state: "expired", completed_at: Time.current)
    reload if updated.positive?
  end

  def acknowledge!(device:, credential_digest: nil)
    expired = false
    result = device.with_lock do
      device.reload
      reload
      raise Refused.new("not_found", :not_found) unless companion_device_id == device.id
      raise Refused.new("unauthorized", :unauthorized) unless authorized_device?(device, credential_digest)
      if ACTIVE_STATES.include?(state) && deadline <= Time.current
        update!(state: "expired", completed_at: Time.current)
        expired = true
        next
      end
      raise Refused.new(state, :conflict) unless ACTIVE_STATES.include?(state)
      raise Refused.new("grant_revoked", :forbidden) unless device.phone_grant_allowed?(agent: agent, action: "photo", chat: chat)

      update!(state: "shown", shown_at: Time.current) if state == "pending"
      self
    end
    raise Refused.new("expired", :gone) if expired
    result
  end

  def decline!(device:, credential_digest: nil)
    expired = false
    result = device.with_lock do
      device.reload
      reload
      raise Refused.new("not_found", :not_found) unless companion_device_id == device.id
      raise Refused.new("unauthorized", :unauthorized) unless authorized_device?(device, credential_digest)
      if ACTIVE_STATES.include?(state) && deadline <= Time.current
        update!(state: "expired", completed_at: Time.current)
        expired = true
        next
      end
      next self if state == "declined"
      raise Refused.new(state, :conflict) unless ACTIVE_STATES.include?(state)

      update!(state: "declined", completed_at: Time.current)
      AuditLog.create!(user: device.phone_owner, account: account, auditable: self,
        action: "companion.phone.photo_declined",
        data: { request_id: obfuscated_id, device_id: device.obfuscated_id })
      self
    end
    raise Refused.new("expired", :gone) if expired
    result
  end

  # Authoritative publication gate under the device lock: credential rotation,
  # revocation, pause, expiry, or loss of access after capture and before Send
  # prevents any attachment from reaching the conversation. If the posted
  # message was later purged (message_id nullified), a retry refuses with
  # conflict rather than re-posting.
  def publish_photo!(device:, file:, caption: nil, credential_digest: nil)
    expired = false
    result = device.with_lock do
      device.reload
      reload
      raise Refused.new("not_found", :not_found) unless companion_device_id == device.id
      raise Refused.new("unauthorized", :unauthorized) unless authorized_device?(device, credential_digest)

      if state == "completed" && message_id.present?
        raise Refused.new("grant_revoked", :forbidden) unless device.phone_grant_allowed?(agent: agent, action: "photo", chat: chat)

        next Messages::PostFromHuman::Result.new(status: :duplicate, message: message, sole_resident: false)
      end

      if ACTIVE_STATES.include?(state) && deadline <= Time.current
        update!(state: "expired", completed_at: Time.current)
        expired = true
        next
      end
      raise Refused.new(state, :conflict) unless ACTIVE_STATES.include?(state)
      raise Refused.new("grant_revoked", :forbidden) unless device.phone_grant_allowed?(agent: agent, action: "photo", chat: chat)

      post_result = Messages::PostFromHuman.new(chat: chat, user: device.phone_owner, content: caption.to_s.strip,
        files: [ file ], client_message_id: "phone-photo:#{device.to_param}:#{obfuscated_id}",
        companion_device: device).call
      unless post_result.created? || (post_result.duplicate? && post_result.message&.persisted?)
        raise Refused.new("not_accepted", :service_unavailable)
      end

      update!(state: "completed", message: post_result.message, completed_at: Time.current)
      AuditLog.create!(user: device.phone_owner, account: account, auditable: self,
        action: "companion.phone.photo_sent",
        data: { request_id: obfuscated_id, device_id: device.obfuscated_id, chat_id: chat.to_param,
          message_id: post_result.message.to_param })
      post_result
    end
    raise Refused.new("expired", :gone) if expired
    result
  end

  def cable_payload
    {
      type: "phone_photo_request",
      request_id: obfuscated_id,
      resident_id: agent.to_param,
      resident_name: agent.name,
      chat_id: chat.to_param,
      chat_title: chat.title_or_default,
      reason: reason,
      deadline: deadline.iso8601(3),
      grant_revision: grant_revision
    }.compact
  end

  private

  def authorized_device?(device, credential_digest)
    return false unless device.phone? && device.active?
    return true if credential_digest.nil?

    device.credential_digest.present? &&
      ActiveSupport::SecurityUtils.secure_compare(device.credential_digest, credential_digest.to_s)
  end

end
