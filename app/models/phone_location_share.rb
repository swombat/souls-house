# Active location share and latest position fix for a phone device (eVwpdj).
#
# Owner-controlled: residents never pull a fix on their own. The owner either:
#   - shares once ("once"): one fix readable by the pinned audience for 15 minutes
#   - starts live location ("live"): continuous updates (1h, 4h, or until_stopped)
#
# Only the latest fix is stored — no history trail. Each start generates a fresh
# share_token and snapshots recipient_ids (intersected with live grants on read).
# Stopping, clearing, expiring (also swept every minute by CompanionSweepJob),
# pausing, or revoking destroys the row immediately so coordinates never linger.
class PhoneLocationShare < ApplicationRecord

  MODES = %w[once live].freeze
  ONCE_TTL = 15.minutes
  LIVE_DURATIONS = {
    "1h" => 1.hour,
    "4h" => 4.hours,
    "until_stopped" => nil
  }.freeze
  STALE_AFTER = 10.minutes
  UNATTENDED_LEASE_TTL = 30.minutes
  MAX_FUTURE_SKEW = 5.minutes

  self.filter_attributes += %i[latitude longitude accuracy_meters captured_at]

  class Refused < StandardError

    attr_reader :code, :status

    def initialize(code, status = :unprocessable_entity)
      @code = code
      @status = status
      super(code)
    end

  end

  belongs_to :account
  belongs_to :companion_device

  validates :mode, inclusion: { in: MODES }
  validates :share_token, presence: true
  validates :started_at, presence: true

  def self.expired_scope(now = Time.current)
    lease_cutoff = now - UNATTENDED_LEASE_TTL
    where(expires_at: ..now).or(
      where(mode: "live").where("COALESCE(last_reported_at, started_at) <= ?", lease_cutoff)
    )
  end

  def self.sweep!(now = Time.current)
    expired_scope(now).delete_all
  end

  def self.purge_if_expired!(share_id, now = Time.current)
    expired_scope(now).where(id: share_id).delete_all
  end

  def expired?(at: Time.current)
    return true if expires_at.present? && expires_at <= at
    if mode == "live"
      lease_anchor = last_reported_at || started_at
      return true if lease_anchor.present? && lease_anchor <= (at - UNATTENDED_LEASE_TTL)
    end

    false
  end

  def stale?(at: Time.current)
    captured_at.present? && (at - captured_at) > STALE_AFTER
  end

  def active_now?(at: Time.current)
    !expired?(at: at)
  end

  def matches_token?(candidate)
    candidate.is_a?(String) && candidate.present? &&
      ActiveSupport::SecurityUtils.secure_compare(share_token, candidate)
  end

  # Device API: share once, start live sharing, or push a background fix for an
  # already-active live share. Background fix updates must carry the active
  # share_id so queued callbacks from an older share can never write to a newer
  # share or resurrect sharing after Stop/expiry.
  def self.record_from_device!(device:, credential_digest:, mode:, action: nil, duration: nil,
    share_id: nil, latitude: nil, longitude: nil, accuracy_meters: nil, captured_at: nil)
    raise Refused.new("invalid_mode", :unprocessable_entity) unless MODES.include?(mode.to_s)

    now = Time.current
    coords = parse_coordinates(latitude, longitude, accuracy_meters, captured_at, now)
    refusal = nil
    result = nil

    device.with_lock do
      verify_device_credential!(device, credential_digest)
      raise Refused.new("device_unavailable", :conflict) unless device.phone? && device.active?
      raise Refused.new("capability_unavailable", :forbidden) unless device.offered_capabilities.include?("location")

      if mode == "once"
        raise Refused.new("coordinates_required", :unprocessable_entity) unless coords
        pinned = active_location_recipient_ids(device)
        raise Refused.new("no_residents_allowed", :conflict) if pinned.empty?

        share = find_or_initialize_by(companion_device: device)
        share.assign_attributes(
          account: device.account,
          share_token: SecureRandom.urlsafe_base64(24),
          mode: "once",
          recipient_ids: pinned,
          started_at: now,
          expires_at: now + ONCE_TTL,
          last_reported_at: now,
          latitude: coords[:latitude],
          longitude: coords[:longitude],
          accuracy_meters: coords[:accuracy_meters],
          captured_at: coords[:captured_at]
        )
        share.save!
        AuditLog.create!(user: device.phone_owner, account: device.account, auditable: device,
          action: "companion.phone.location_shared_once",
          data: { device_id: device.obfuscated_id, expires_at: share.expires_at.iso8601 })
        result = share
      elsif action.to_s == "start"
        pinned = active_location_recipient_ids(device)
        raise Refused.new("no_residents_allowed", :conflict) if pinned.empty?
        dur_key = duration.to_s.presence || "1h"
        raise Refused.new("invalid_duration", :unprocessable_entity) unless LIVE_DURATIONS.key?(dur_key)

        ttl = LIVE_DURATIONS.fetch(dur_key)
        share = find_or_initialize_by(companion_device: device)
        share.assign_attributes(
          account: device.account,
          share_token: SecureRandom.urlsafe_base64(24),
          mode: "live",
          recipient_ids: pinned,
          started_at: now,
          expires_at: ttl ? now + ttl : nil,
          last_reported_at: now,
          latitude: coords&.fetch(:latitude),
          longitude: coords&.fetch(:longitude),
          accuracy_meters: coords&.fetch(:accuracy_meters),
          captured_at: coords&.fetch(:captured_at)
        )
        share.save!
        AuditLog.create!(user: device.phone_owner, account: device.account, auditable: device,
          action: "companion.phone.location_live_started",
          data: { device_id: device.obfuscated_id, duration: dur_key, expires_at: share.expires_at&.iso8601 })
        result = share
      else
        raise Refused.new("coordinates_required", :unprocessable_entity) unless coords

        share = find_by(companion_device: device)
        if share&.expired?(at: now)
          # Delete the expired row and let the transaction commit before raising
          # Refused so the purge is not rolled back.
          purge_if_expired!(share.id, now)
          refusal = Refused.new("not_sharing", :conflict)
        elsif share.nil? || share.mode != "live" || !share.matches_token?(share_id)
          refusal = Refused.new("not_sharing", :conflict)
        else
          share.update!(
            last_reported_at: now,
            latitude: coords[:latitude],
            longitude: coords[:longitude],
            accuracy_meters: coords[:accuracy_meters],
            captured_at: coords[:captured_at]
          )
          result = share
        end
      end
    end

    raise refusal if refusal
    result
  end

  # Stop sharing and wipe coordinates immediately. Always bound to share_id so
  # a stale tab or queued device stop from an older share cannot stop a newer one.
  def self.stop!(device:, share_id:, actor: nil, credential_digest: nil)
    raise Refused.new("share_id_required", :unprocessable_entity) unless share_id.is_a?(String) && share_id.present?

    device.with_lock do
      if credential_digest
        verify_device_credential!(device, credential_digest)
      elsif actor
        raise ArgumentError, "device revoked" if device.revoked_at
      else
        raise ArgumentError, "actor or credential_digest required"
      end

      current = find_by(companion_device: device)
      return false unless current&.matches_token?(share_id)

      existed = device.clear_phone_location_share!
      if existed
        AuditLog.create!(user: actor || device.phone_owner, account: device.account, auditable: device,
          action: "companion.phone.location_stopped",
          data: { device_id: device.obfuscated_id })
      end
      existed
    end
  end

  # Resident API: live-evaluated grant check intersected with the share's pinned
  # audience. Purges expired rows cleanly by row id + expiry predicate.
  def self.read_for_resident!(device:, agent:)
    raise Refused.new("not_granted", :forbidden) unless device.phone_location_allowed?(agent: agent)

    now = Time.current
    share = device.phone_location_share
    return { status: "unavailable", reason: "not_sharing" } unless share

    if share.expired?(at: now)
      device.with_lock { purge_if_expired!(share.id, now) }
      return { status: "unavailable", reason: "expired" }
    end

    unless Array(share.recipient_ids).include?(agent.to_param)
      return { status: "unavailable", reason: "not_in_share" }
    end

    if share.latitude.nil? || share.longitude.nil? || share.captured_at.nil?
      return {
        status: "unavailable",
        reason: "awaiting_fix",
        mode: share.mode,
        started_at: share.started_at.iso8601(3),
        expires_at: share.expires_at&.iso8601(3)
      }
    end

    {
      status: share.stale?(at: now) ? "stale" : "available",
      mode: share.mode,
      latitude: share.latitude.to_f,
      longitude: share.longitude.to_f,
      accuracy_meters: share.accuracy_meters,
      captured_at: share.captured_at.iso8601(3),
      age_seconds: [ (now - share.captured_at).round, 0 ].max,
      started_at: share.started_at.iso8601(3),
      expires_at: share.expires_at&.iso8601(3)
    }
  end

  def self.active_location_recipient_ids(device)
    active_ids = Agent.where(account_id: device.account_id, active: true).map(&:to_param)
    device.phone_grants.select { |g| g["action"] == "location" && active_ids.include?(g["resident_id"]) }
      .map { |g| g["resident_id"] }.uniq
  end

  def self.verify_device_credential!(device, credential_digest)
    unless credential_digest.is_a?(String) && device.credential_digest.present? &&
        ActiveSupport::SecurityUtils.secure_compare(device.credential_digest, credential_digest)
      raise Refused.new("unauthorized", :unauthorized)
    end
  end

  def self.parse_coordinates(latitude, longitude, accuracy_meters, captured_at, now)
    return nil if latitude.nil? && longitude.nil?
    raise Refused.new("invalid_coordinates", :unprocessable_entity) if latitude.nil? || longitude.nil?

    lat = Float(latitude)
    lng = Float(longitude)
    raise Refused.new("invalid_coordinates", :unprocessable_entity) unless lat.finite? && lng.finite? &&
      lat.between?(-90.0, 90.0) && lng.between?(-180.0, 180.0)

    acc = nil
    if accuracy_meters.present?
      acc = Float(accuracy_meters)
      raise Refused.new("invalid_coordinates", :unprocessable_entity) unless acc.finite? && acc >= 0.0
    end

    ts = now
    if captured_at.present?
      ts = Time.iso8601(captured_at.to_s)
      ts = now if ts > now + MAX_FUTURE_SKEW
    end

    { latitude: lat, longitude: lng, accuracy_meters: acc, captured_at: ts }
  rescue ArgumentError, TypeError
    raise Refused.new("invalid_coordinates", :unprocessable_entity)
  end

  def status_json
    {
      active: active_now?,
      share_id: share_token,
      mode: mode,
      recipient_ids: Array(recipient_ids),
      started_at: started_at.iso8601(3),
      expires_at: expires_at&.iso8601(3),
      captured_at: captured_at&.iso8601(3),
      accuracy_meters: accuracy_meters,
      stale: stale?
    }
  end

end
