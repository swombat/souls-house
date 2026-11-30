# Active location share and latest position fix for a phone device (eVwpdj).
#
# Owner-controlled: residents never pull a fix on their own. The owner either:
#   - shares once ("once"): one fix readable by allowed residents for 15 minutes
#   - starts live location ("live"): continuous updates (1h, 4h, or until_stopped)
#
# Only the latest fix is stored — no history trail. Stopping, clearing,
# expiring, pausing, or revoking destroys the row immediately so coordinates
# never linger.
class PhoneLocationShare < ApplicationRecord

  MODES = %w[once live].freeze
  ONCE_TTL = 15.minutes
  LIVE_DURATIONS = {
    "1h" => 1.hour,
    "4h" => 4.hours,
    "until_stopped" => nil
  }.freeze
  STALE_AFTER = 10.minutes
  MAX_FUTURE_SKEW = 5.minutes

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
  validates :started_at, presence: true

  def expired?(at: Time.current)
    expires_at.present? && expires_at <= at
  end

  def stale?(at: Time.current)
    captured_at.present? && (at - captured_at) > STALE_AFTER
  end

  def active_now?(at: Time.current)
    !expired?(at: at)
  end

  # Device API: share once, start live sharing, or push a background fix for an
  # already-active live share. A stray fix update after Stop is refused with
  # 409 (not_sharing) so background callbacks can never resurrect sharing.
  def self.record_from_device!(device:, credential_digest:, mode:, action: nil, duration: nil,
    latitude: nil, longitude: nil, accuracy_meters: nil, captured_at: nil)
    raise Refused.new("invalid_mode", :unprocessable_entity) unless MODES.include?(mode.to_s)

    now = Time.current
    coords = parse_coordinates(latitude, longitude, accuracy_meters, captured_at, now)

    device.with_lock do
      verify_device_credential!(device, credential_digest)
      raise Refused.new("device_unavailable", :conflict) unless device.phone? && device.active?
      raise Refused.new("capability_unavailable", :forbidden) unless device.offered_capabilities.include?("location")

      if mode == "once"
        raise Refused.new("coordinates_required", :unprocessable_entity) unless coords
        raise Refused.new("no_residents_allowed", :conflict) if device.phone_grants.none? { |g| g["action"] == "location" }

        share = find_or_initialize_by(companion_device: device)
        share.assign_attributes(
          account: device.account,
          mode: "once",
          started_at: now,
          expires_at: now + ONCE_TTL,
          latitude: coords[:latitude],
          longitude: coords[:longitude],
          accuracy_meters: coords[:accuracy_meters],
          captured_at: coords[:captured_at]
        )
        share.save!
        AuditLog.create!(user: device.phone_owner, account: device.account, auditable: device,
          action: "companion.phone.location_shared_once",
          data: { device_id: device.obfuscated_id, expires_at: share.expires_at.iso8601 })
        return share
      end

      # mode == "live"
      if action.to_s == "start"
        raise Refused.new("no_residents_allowed", :conflict) if device.phone_grants.none? { |g| g["action"] == "location" }
        dur_key = duration.to_s.presence || "1h"
        raise Refused.new("invalid_duration", :unprocessable_entity) unless LIVE_DURATIONS.key?(dur_key)

        ttl = LIVE_DURATIONS.fetch(dur_key)
        share = find_or_initialize_by(companion_device: device)
        share.assign_attributes(
          account: device.account,
          mode: "live",
          started_at: now,
          expires_at: ttl ? now + ttl : nil,
          latitude: coords&.fetch(:latitude),
          longitude: coords&.fetch(:longitude),
          accuracy_meters: coords&.fetch(:accuracy_meters),
          captured_at: coords&.fetch(:captured_at)
        )
        share.save!
        AuditLog.create!(user: device.phone_owner, account: device.account, auditable: device,
          action: "companion.phone.location_live_started",
          data: { device_id: device.obfuscated_id, duration: dur_key, expires_at: share.expires_at&.iso8601 })
        return share
      end

      # Background fix update on an already-active live share.
      raise Refused.new("coordinates_required", :unprocessable_entity) unless coords

      share = find_by(companion_device: device)
      if share.nil? || share.mode != "live" || share.expired?(at: now)
        share&.destroy! if share&.expired?(at: now)
        raise Refused.new("not_sharing", :conflict)
      end

      share.update!(
        latitude: coords[:latitude],
        longitude: coords[:longitude],
        accuracy_meters: coords[:accuracy_meters],
        captured_at: coords[:captured_at]
      )
      share
    end
  end

  # Stop sharing and wipe coordinates immediately. Callable by the phone itself
  # (with credential_digest) or from Devices web UI (owner or admin actor).
  def self.stop!(device:, actor: nil, credential_digest: nil)
    device.with_lock do
      if credential_digest
        verify_device_credential!(device, credential_digest)
      elsif actor
        raise ArgumentError, "device revoked" if device.revoked_at
      else
        raise ArgumentError, "actor or credential_digest required"
      end

      existed = device.clear_phone_location_share!
      if existed
        AuditLog.create!(user: actor || device.phone_owner, account: device.account, auditable: device,
          action: "companion.phone.location_stopped",
          data: { device_id: device.obfuscated_id })
      end
      existed
    end
  end

  # Resident API: live-evaluated grant check, never cached. Clears expired rows
  # on read so stale expired coordinates are never returned.
  def self.read_for_resident!(device:, agent:)
    raise Refused.new("not_granted", :forbidden) unless device.phone_location_allowed?(agent: agent)

    now = Time.current
    share = device.phone_location_share
    return { status: "unavailable", reason: "not_sharing" } unless share

    if share.expired?(at: now)
      device.with_lock do
        current = find_by(companion_device: device)
        current.destroy! if current&.expired?(at: now)
      end
      return { status: "unavailable", reason: "expired" }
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
      mode: mode,
      started_at: started_at.iso8601(3),
      expires_at: expires_at&.iso8601(3),
      captured_at: captured_at&.iso8601(3),
      accuracy_meters: accuracy_meters,
      stale: stale?
    }
  end

end
