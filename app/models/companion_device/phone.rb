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

  PHONE_ACTIONS = %w[photo location].freeze
  PHONE_CAPABILITY = { "photo" => "camera", "location" => "location" }.freeze

  # Raised when the owner saves a list of residents from a page that was
  # drawn before someone else changed this phone's grants: saving it would
  # quietly put back a grant that was just turned off.
  class StaleGrants < StandardError; end

  included do
    has_many :phone_photo_requests, dependent: :destroy
    has_one :phone_location_share, dependent: :destroy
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

  # Evaluated live, never cached: checks device, owner membership, resident
  # active state, and the (resident, "location") grant.
  def phone_location_allowed?(agent:)
    return false unless phone? && active?
    return false unless offered_capabilities.include?("location")
    return false unless agent && agent.account_id == account_id && agent.reload.active?

    phone_grants.include?({ "resident_id" => agent.to_param, "action" => "location" })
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

    with_lock do
      raise ArgumentError, "device revoked" if revoked_at

      current = phone_grants
      removed = current.reject! { |grant| grant == { "resident_id" => resident_id.to_s, "action" => action } }
      return false unless removed

      update!(policy: policy.merge("phone_grants" => current), grant_revision: grant_revision + 1)
      AuditLog.create!(user: actor, account: account, auditable: self, action: "companion.phone.grant_removed",
        data: { device_id: obfuscated_id, resident_id: resident_id.to_s, action: action, grant_revision: grant_revision })

      cancel_phone_requests_from!(resident_id) if action == "photo"
      prune_phone_location_recipients!([ resident_id.to_s ]) if action == "location"
      true
    end
  end

  # Owner-only: the whole list of residents who may ask for one action, saved
  # at once (Daniel, eVwpdj: not one resident at a time). Residents left off
  # lose the grant, and their active requests are cancelled. The page sends
  # the grant_revision it was drawn from, and a newer one refuses the save.
  # Returns true if anything changed.
  def set_phone_action_residents!(action:, agents:, actor:, expected_revision:)
    raise ArgumentError, "not a phone device" unless phone?
    raise ArgumentError, "unknown phone action" unless PHONE_ACTIONS.include?(action)

    with_lock do
      raise ArgumentError, "device revoked" if revoked_at
      raise CompanionDevice::Pocket::NotOwner unless owned_by?(actor)
      raise StaleGrants unless expected_revision.to_s == grant_revision.to_s
      raise ArgumentError, "capability unavailable" unless offered_capabilities.include?(PHONE_CAPABILITY.fetch(action))
      unless agents.all? { |agent| agent && agent.account_id == account_id && agent.reload.active? }
        raise ArgumentError, "resident unavailable"
      end

      # The list covers the residents the owner can tick: active ones. A grant
      # held by a resident who has since gone inactive isn't on the list, so a
      # save leaves it alone; the card shows it apart with its own Turn off
      # (Mira, #1222).
      active_ids = Agent.where(account_id: account_id, active: true).map(&:to_param)
      current = phone_grants
      before = current.select { |g| g["action"] == action && active_ids.include?(g["resident_id"]) }
        .map { |g| g["resident_id"] }
      wanted = agents.map(&:to_param).uniq
      added = wanted - before
      removed = before - wanted
      return false if added.empty? && removed.empty?

      kept = current.reject { |g| g["action"] == action && removed.include?(g["resident_id"]) }
      kept += added.map { |id| { "resident_id" => id, "action" => action } }
      update!(policy: policy.merge("phone_grants" => kept), grant_revision: grant_revision + 1)
      added.each do |id|
        AuditLog.create!(user: actor, account: account, auditable: self, action: "companion.phone.grant_added",
          data: { device_id: obfuscated_id, resident_id: id, action: action, grant_revision: grant_revision })
      end
      removed.each do |id|
        AuditLog.create!(user: actor, account: account, auditable: self, action: "companion.phone.grant_removed",
          data: { device_id: obfuscated_id, resident_id: id, action: action, grant_revision: grant_revision })
        cancel_phone_requests_from!(id) if action == "photo"
      end
      prune_phone_location_recipients!(removed) if action == "location" && removed.any?
      true
    end
  end

  # Called inside the device lock when pausing or revoking a phone.
  def cancel_active_phone_requests!
    return unless phone?

    clear_phone_location_share!
    active = PhonePhotoRequest.where(companion_device: self, state: PhonePhotoRequest::ACTIVE_STATES).to_a
    return if active.empty?

    PhonePhotoRequest.where(id: active.map(&:id)).update_all(state: "cancelled", completed_at: Time.current)
    device = self
    ids = active.map(&:obfuscated_id)
    ActiveRecord.after_all_transactions_commit do
      ids.each { |rid| CompanionChannel.broadcast_to(device, { type: "phone_request_cancelled", request_id: rid }) }
    end
  end

  # Called inside the device lock: wipes the stored location fix and notifies
  # the phone to halt background tracking once the transaction commits.
  # Called inside the device lock when one or more residents lose location
  # access: removes them from the active share's pinned audience so re-granting
  # later cannot restore access to the old fix, and clears the share if no
  # pinned recipients remain.
  def prune_phone_location_recipients!(removed_ids)
    return false unless phone? && removed_ids.any?

    share = PhoneLocationShare.find_by(companion_device_id: id)
    return false unless share

    remaining = Array(share.recipient_ids) - removed_ids.map(&:to_s)
    if remaining.empty?
      clear_phone_location_share!
    elsif remaining != share.recipient_ids
      share.update!(recipient_ids: remaining)
      true
    else
      false
    end
  end

  def clear_phone_location_share!
    return false unless phone?

    share = PhoneLocationShare.find_by(companion_device_id: id)
    return false unless share

    share_id = share.share_token
    deleted = PhoneLocationShare.where(id: share.id).delete_all
    return false if deleted == 0

    device = self
    ActiveRecord.after_all_transactions_commit do
      CompanionChannel.broadcast_to(device, { type: "phone_location_stopped", share_id: share_id })
    end
    true
  end

  private

  # Inside the device lock: cancel one resident's active photo requests on
  # this phone and tell the phone once the change commits.
  def cancel_phone_requests_from!(resident_id)
    agent_id = Agent.decode_id(resident_id.to_s) rescue nil
    return unless agent_id

    cancelled = PhonePhotoRequest.where(companion_device: self, agent_id: agent_id,
      state: PhonePhotoRequest::ACTIVE_STATES).to_a
    return if cancelled.empty?

    PhonePhotoRequest.where(id: cancelled.map(&:id)).update_all(state: "cancelled", completed_at: Time.current)
    device = self
    ids = cancelled.map(&:obfuscated_id)
    ActiveRecord.after_all_transactions_commit do
      ids.each { |rid| CompanionChannel.broadcast_to(device, { type: "phone_request_cancelled", request_id: rid }) }
    end
  end

end
