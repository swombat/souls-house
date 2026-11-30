# Per-resident action grants on a phone device (eVwpdj; per resident since
# Daniel JzmzBZ: "the permission's either granted to the resident or not").
#
# A phone starts with no grants. Only the phone's owner can grant a resident
# permission to ask for a photo; the owner or an account admin can turn that
# grant off. A request still names the conversation it comes from, and the
# photo lands there, so every request also needs a conversation the owner can
# see and the resident is in. Revoking a grant, pausing, or removing the phone
# immediately cancels any active photo requests and stops late sends.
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
    # Grants stored before the per-resident change carried a chat_id. They
    # were consent for one conversation, so they grant nothing now (Mira,
    # #1219 review): the owner allows the resident again, knowingly. The
    # owner's next grant change clears them from storage.
    Array(policy["phone_grants"]).reject { |g| g.key?("chat_id") }
      .map { |g| g.slice("resident_id", "action") }.uniq
  end

  # How many one-conversation grants from before the change are still
  # stored, so the card can say they were turned off.
  def retired_phone_grant_count
    Array(policy["phone_grants"]).count { |g| g.key?("chat_id") }
  end

  def phone_grants_for(agent)
    return [] unless phone? && agent && agent.account_id == account_id

    phone_grants.select { |g| g["resident_id"] == agent.to_param }
  end

  # Evaluated live, never cached: checks the device, owner membership, owner
  # visibility of the conversation, resident membership in the conversation,
  # and the (resident, action) grant.
  def phone_grant_allowed?(agent:, action:, chat:)
    return false unless phone? && active? && PHONE_ACTIONS.include?(action)
    return false unless offered_capabilities.include?(PHONE_CAPABILITY.fetch(action))
    return false unless agent && agent.account_id == account_id && agent.reload.active?
    return false unless chat && chat.account_id == account_id && chat.kept? && !chat.archived?
    return false unless chat.visible_to?(phone_owner)
    return false unless chat.chat_agents.exists?(agent_id: agent.id)

    phone_grants.include?({ "resident_id" => agent.to_param, "action" => action })
  end

  # Owner-only: grant one resident permission to ask for one action.
  # Returns true if added, false if already granted.
  def grant_phone_action!(agent:, action:, actor:)
    raise ArgumentError, "not a phone device" unless phone?
    raise ArgumentError, "unknown phone action" unless PHONE_ACTIONS.include?(action)

    with_lock do
      raise ArgumentError, "device revoked" if revoked_at
      raise CompanionDevice::Pocket::NotOwner unless owned_by?(actor)
      raise ArgumentError, "capability unavailable" unless offered_capabilities.include?(PHONE_CAPABILITY.fetch(action))
      raise ArgumentError, "resident unavailable" unless agent && agent.account_id == account_id && agent.reload.active?

      entry = { "resident_id" => agent.to_param, "action" => action }
      current = phone_grants
      return false if current.include?(entry)

      current << entry
      update!(policy: policy.merge("phone_grants" => current), grant_revision: grant_revision + 1)
      AuditLog.create!(user: actor, account: account, auditable: self, action: "companion.phone.grant_added",
        data: { device_id: obfuscated_id, resident_id: agent.to_param, action: action, grant_revision: grant_revision })
      true
    end
  end

  # Owner or account admin: remove a resident's grant and immediately cancel
  # any active photo requests from that resident on this phone.
  def revoke_phone_action!(resident_id:, action:, actor:)
    raise ArgumentError, "not a phone device" unless phone?
    raise ArgumentError, "unknown phone action" unless PHONE_ACTIONS.include?(action)

    device = self
    with_lock do
      raise ArgumentError, "device revoked" if revoked_at

      current = phone_grants
      removed = current.reject! { |grant| grant == { "resident_id" => resident_id.to_s, "action" => action } }
      return false unless removed

      update!(policy: policy.merge("phone_grants" => current), grant_revision: grant_revision + 1)
      AuditLog.create!(user: actor, account: account, auditable: self, action: "companion.phone.grant_removed",
        data: { device_id: obfuscated_id, resident_id: resident_id.to_s, action: action, grant_revision: grant_revision })

      agent_id = Agent.decode_id(resident_id.to_s) rescue nil
      if agent_id
        cancelled = PhonePhotoRequest.where(companion_device: self, agent_id: agent_id,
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
