class CompanionChannel < ApplicationCable::Channel

  def self.companion_device_channel?
    true
  end

  def subscribed
    device = current_companion_device
    return reject unless device

    device.with_lock do
      return reject unless device.revoked_at.nil? && !device.paused? && !device.account.reload.disabled?

      if device.connection_epoch.present?
        AuditLog.create!(account: device.account, auditable: device,
          action: "companion.device.epoch_takeover", data: { device_id: device.obfuscated_id, level: "info" })
      end
      if device.computer?
        CompanionOperation.where(companion_device: device, state: CompanionOperation::ACTIVE_STATES)
          .update_all(state: "lost", outcome: "changed")
      end
      @epoch = SecureRandom.uuid
      device.update!(connection_epoch: @epoch, **(device.computer? ? settled_session : {}))
      stream_for(device, coder: ActiveSupport::JSON) { |message| relay(message) }
      ready = { type: "ready", device_id: device.obfuscated_id, connection_epoch: @epoch,
        grant_revision: device.grant_revision, paused: device.paused? }
      ready[:policy] = device.policy unless device.phone?
      ready.merge!(kind: "pocket", **device.consent_state) if device.pocket?
      ready.merge!(kind: "phone") if device.phone?
      transmit(ready)
      # Each reply's voice that finished while the device was away follows
      # "ready" (CompanionDevice::Pocket); the firmware plays each clip once.
      device.pocket_audio_payloads(@epoch).each { |audio| transmit(audio) } if device.pocket?
      # A phone photo request survives brief mobile camera socket reconnects
      # until its deadline or revocation; re-announce active ones on reconnect.
      if device.phone?
        PhonePhotoRequest.where(companion_device: device, state: PhonePhotoRequest::ACTIVE_STATES)
          .where("deadline > ?", Time.current).includes(:agent, :chat).order(:id).each do |req|
          transmit(req.cable_payload) if req.deliverable_on?(device)
        end
      end
    end
  end

  # The companion's report of its local ceiling, sent once after "ready".
  # Stored only while this subscription's epoch is still the device's
  # current one; anything else is dropped without a reply.
  def report_ceiling(data)
    return unless @epoch && current_companion_device.computer?

    current_companion_device.record_ceiling_report!(epoch: @epoch, claimed_epoch: data["connection_epoch"],
      ceiling: data["ceiling"], execute_lifecycle_accepted: data["execute_lifecycle_accepted"])
  end

  def unsubscribed
    return unless @epoch

    current_companion_device.with_lock do
      if current_companion_device.connection_epoch == @epoch
        current_companion_device.update!(connection_epoch: nil)
        if current_companion_device.computer?
          CompanionOperation.where(companion_device: current_companion_device, state: CompanionOperation::ACTIVE_STATES)
            .update_all(state: "lost", outcome: "changed")
        end
      end
    end
    stop_all_streams
  end

  private

  # A computer writes its new credential to disk before it opens this socket
  # (runOnce in the companion's client.go, in every release), so once it is
  # here the stored answer that would let it retry the rotation has done its
  # job. Left in place, it refused the reconnect that follows a permission
  # change for the rest of the 60 seconds, and a computer whose Chrome access
  # had just been turned on went offline.
  def settled_session
    { session_response: nil, session_retry_until: nil }
  end

  # A pocket's replies are checked once more at the socket (Mira, JnwomB):
  # stamped with the epoch they were delivered under, and sent only while
  # that is still this subscription's epoch and the device is still active.
  # A reply queued for a socket that a pause, revoke or reconnect has since
  # replaced is dropped here.
  def relay(message)
    if message.is_a?(Hash) && CompanionDevice::Pocket::GUARDED_TYPES.include?(message["type"])
      device = CompanionDevice.find_by(id: current_companion_device.id)
      return unless @epoch && message["epoch"] == @epoch && device&.active? && device.connection_epoch == @epoch
      # A consent that a later change has overtaken never goes down, so a
      # late "on" can't follow an "off" (Mira, jLQOLG).
      return if message["type"] == "consent" && message["consent_revision"] != device.consent_revision
      # A reply or its voice goes down only while it is still one of the
      # stone's current replies, in the conversation it points at now, with
      # its owner still able to read that conversation (eKmnrJ, Mira #1089).
      return if device.pocket? && %w[reply audio].include?(message["type"]) && !device.pocket_reply(message["message_id"])
    elsif message.is_a?(Hash) && message["type"] == "phone_photo_request"
      return unless @epoch

      device = CompanionDevice.find_by(id: current_companion_device.id)
      return unless device

      device.with_lock do
        device.reload
        return unless device.phone? && device.active? && device.connection_epoch == @epoch

        req = begin
          PhonePhotoRequest.includes(:agent, :chat).find_by(id: PhonePhotoRequest.decode_id(message["request_id"].to_s))
        rescue Hashids::InputError
          nil
        end
        return unless req&.deliverable_on?(device)

        transmit(req.cable_payload)
      end
      return
    end
    transmit(message)
  end

end
