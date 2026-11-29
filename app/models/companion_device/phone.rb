# Per-conversation action grants on a phone device (eVwpdj, Mira JXkpRr).
#
# A phone starts with no grants. Only the phone's owner can grant a resident
# permission to ask for a photo in a specific conversation; the owner or an
# account admin can turn that grant off. Revoking a grant, pausing, or removing
# the phone immediately cancels any active photo requests and stops late sends.
module CompanionDevice::Phone

  extend ActiveSupport::Concern

  PHONE_ACTIONS = %w[photo].freeze
  PHONE_CAPABILITY = { "photo" => "camera" }.freeze

  included do
    has_many :phone_photo_requests, dependent: :destroy
  end

  def phone_owner
    companion_enrollment_grant.created_by_user
  end

  def phone_grants
    Array(policy["phone_grants"])
  end

  def phone_grants_for(agent)
    return [] unless phone? && agent && agent.account_id == account_id

    phone_grants.select { |g| g["resident_id"] == agent.to_param }
  end

  # Evaluated live, never cached: checks the device, owner membership, owner
  # visibility of the conversation, resident membership in the conversation,
  # and the exact (resident, action, conversation) grant.
  def phone_grant_allowed?(agent:, action:, chat:)
    return false unless phone? && active? && PHONE_ACTIONS.include?(action)
    return false unless offered_capabilities.include?(PHONE_CAPABILITY.fetch(action))
    return false unless agent && agent.account_id == account_id && agent.reload.active?
    return false unless chat && chat.account_id == account_id && chat.kept? && !chat.archived?
    return false unless chat.visible_to?(phone_owner)
    return false unless chat.chat_agents.exists?(agent_id: agent.id)

    phone_grants.any? do |grant|
      grant["resident_id"] == agent.to_param &&
        grant["action"] == action &&
        grant["chat_id"] == chat.to_param
    end
  end

  # Owner-only: grant one resident permission to ask for one action in one
  # conversation. Returns true if added, false if already granted.
  def grant_phone_action!(agent:, action:, chat:, actor:)
    raise ArgumentError, "not a phone device" unless phone?
    raise ArgumentError, "unknown phone action" unless PHONE_ACTIONS.include?(action)

    with_lock do
      raise ArgumentError, "device revoked" if revoked_at
      raise CompanionDevice::Pocket::NotOwner unless owned_by?(actor)
      raise ArgumentError, "capability unavailable" unless offered_capabilities.include?(PHONE_CAPABILITY.fetch(action))
      raise ArgumentError, "resident unavailable" unless agent && agent.account_id == account_id && agent.reload.active?
      raise ArgumentError, "conversation unavailable" unless chat && chat.account_id == account_id &&
        chat.kept? && !chat.archived? && chat.visible_to?(actor)
      raise ArgumentError, "resident not in conversation" unless chat.chat_agents.exists?(agent_id: agent.id)

      entry = { "resident_id" => agent.to_param, "action" => action, "chat_id" => chat.to_param }
      current = phone_grants.map(&:dup)
      return false if current.include?(entry)

      current << entry
      update!(policy: policy.merge("phone_grants" => current), grant_revision: grant_revision + 1)
      AuditLog.create!(user: actor, account: account, auditable: self, action: "companion.phone.grant_added",
        data: { device_id: obfuscated_id, resident_id: agent.to_param, action: action, chat_id: chat.to_param,
          grant_revision: grant_revision })
      true
    end
  end

  # Owner or account admin: remove a per-conversation grant and immediately
  # cancel any active photo requests for that resident and conversation.
  def revoke_phone_action!(resident_id:, action:, chat_id:, actor:)
    raise ArgumentError, "not a phone device" unless phone?
    raise ArgumentError, "unknown phone action" unless PHONE_ACTIONS.include?(action)

    device = self
    with_lock do
      raise ArgumentError, "device revoked" if revoked_at

      current = phone_grants.map(&:dup)
      removed = current.reject! do |grant|
        grant["resident_id"] == resident_id.to_s &&
          grant["action"] == action &&
          grant["chat_id"] == chat_id.to_s
      end
      return false unless removed

      update!(policy: policy.merge("phone_grants" => current), grant_revision: grant_revision + 1)
      AuditLog.create!(user: actor, account: account, auditable: self, action: "companion.phone.grant_removed",
        data: { device_id: obfuscated_id, resident_id: resident_id.to_s, action: action, chat_id: chat_id.to_s,
          grant_revision: grant_revision })

      agent_id = Agent.decode_id(resident_id.to_s) rescue nil
      decoded_chat_id = Chat.decode_id(chat_id.to_s) rescue nil
      if agent_id && decoded_chat_id
        cancelled = PhonePhotoRequest.where(companion_device: self, agent_id: agent_id, chat_id: decoded_chat_id,
          state: PhonePhotoRequest::ACTIVE_STATES).to_a
        if cancelled.any?
          PhonePhotoRequest.where(id: cancelled.map(&:id)).update_all(state: "cancelled", completed_at: Time.current)
          ids = cancelled.map(&:obfuscated_id)
          ActiveRecord.after_all_transactions_commit do
            ids.each { |rid| CompanionChannel.broadcast_to(device, { type: "phone_request_cancelled", request_id: rid }) }
          end
        end
      end
      true
    end
  end

  # Called inside the device lock when pausing or revoking a phone.
  def cancel_active_phone_requests!
    return unless phone?

    active = PhonePhotoRequest.where(companion_device: self, state: PhonePhotoRequest::ACTIVE_STATES).to_a
    return if active.empty?

    PhonePhotoRequest.where(id: active.map(&:id)).update_all(state: "cancelled", completed_at: Time.current)
    device = self
    ids = active.map(&:obfuscated_id)
    ActiveRecord.after_all_transactions_commit do
      ids.each { |rid| CompanionChannel.broadcast_to(device, { type: "phone_request_cancelled", request_id: rid }) }
    end
  end

end
