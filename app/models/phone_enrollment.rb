# A phone registering itself from inside the mobile app (eVwpdj).
#
# It registers an installation; it grants nothing (Mira, JXkpRr). A signed-in
# person in the app is already who the phone would belong to, so there is no
# pairing code. What the session can't prove is that the request comes from
# the app's native code and not from web content, so authority is split:
#
# 1. Native code makes an installation secret on first launch and keeps it in
#    Keychain or Keystore. The page is only ever given its SHA-256.
# 2. The signed-in page opens a grant (open!) bound to the person, the house
#    and that digest. It is single-use and lives for minutes.
# 3. Native code redeems the grant with the secret itself (redeem!) and keeps
#    the device credential it gets back. The credential never reaches the
#    page, and a page that leaks the grant can't redeem it.
#
# One live phone device per installation per house. Redeeming again finds it
# and rotates its credential, so relaunches and retries never make a second
# one. If a different person enrols the same installation, every live device
# of the previous person's on it is revoked ("superseded"): an account switch
# ends the old binding on the server, not only in the Keychain. Signing out
# in the app revokes the device as "signed_out". A removal by a person on the
# Devices page is different: that installation then refuses to re-enrol
# itself for that person ("removed") until they ask to add it again.
#
# The phone starts with no residents and every capability off.
class PhoneEnrollment

  LIFETIME = 5.minutes
  SECRET = /\Ashpi_[A-Za-z0-9_-]{43}\z/
  TOKEN = /\Ashce_[A-Za-z0-9_-]{43}\z/
  # What the first slice offers residents to ask for. Off until granted.
  CAPABILITIES = %w[camera location].freeze
  DEFAULT_CAPABILITIES = %w[camera].freeze
  # Advisory lock namespace ("phon" in ASCII) for pg_advisory_xact_lock(int, int).
  INSTALLATION_LOCK_NAMESPACE = 1_885_892_462

  class Refused < StandardError

    attr_reader :code

    def initialize(code)
      @code = code
      super(code)
    end

  end

  def self.digest(secret) = Digest::SHA256.hexdigest(secret)

  # Serialises phone enrolment and revocation for one installation across
  # houses. Always acquired before row locks on grants or devices so concurrent
  # redemptions and removals share one lock order.
  def self.with_installation_lock(installation_digest)
    CompanionDevice.transaction do
      CompanionDevice.connection.execute(
        CompanionDevice.sanitize_sql_array(
          [ "SELECT pg_advisory_xact_lock(?, hashtext(?))", INSTALLATION_LOCK_NAMESPACE, installation_digest ]
        )
      )
      yield
    end
  end

  # From the signed-in page. Returns [grant, enrollment_token].
  def self.open!(account:, user:, installation_digest:, name:, request_id:, readd: false, capabilities: nil)
    raise Refused, "invalid" unless installation_digest.is_a?(String) &&
      CompanionEnrollmentGrant::INSTALLATION_DIGEST.match?(installation_digest) &&
      name.is_a?(String) && name.strip.bytesize.between?(1, 100) && !name.match?(/[[:cntrl:]]/) &&
      request_id.is_a?(String) && CompanionEnrollmentGrant::REQUEST_ID.match?(request_id)
    # Only a person who belongs to the house can add their own phone to it;
    # a site admin's reach into other houses doesn't extend to this.
    raise Refused, "not_member" unless user&.confirmed_memberships&.exists?(account_id: account.id)
    raise Refused, "disabled" if account.disabled?
    offered = capabilities.nil? ? DEFAULT_CAPABILITIES : Array(capabilities).map(&:to_s).uniq
    raise Refused, "invalid" unless offered.any? && (offered - CAPABILITIES).empty?

    with_installation_lock(installation_digest) do
      raise Refused, "removed" if removed_for?(account, user, installation_digest) && readd != true

      token = "#{CompanionEnrollmentGrant::TOKEN_PREFIX}#{SecureRandom.urlsafe_base64(32)}"
      grant = CompanionEnrollmentGrant.create!(account: account, created_by_user: user, kind: "phone",
        name: name.strip, device_request_id: request_id, policy: { "residents" => [] },
        expires_at: LIFETIME.from_now, installation_digest: installation_digest, readd: readd == true,
        offered_capabilities: offered, token_digest: Digest::SHA256.hexdigest(token))
      AuditLog.create!(user: user, account: account, auditable: grant, action: "companion.phone.enrollment_opened",
        data: { enrollment_grant_id: grant.obfuscated_id, readd: readd == true })
      [ grant, token ]
    end
  end

  # The newest phone device this person had on this installation in this house
  # was removed by a person, and nothing this person owns has replaced it.
  def self.removed_for?(account, user, installation_digest)
    latest = CompanionDevice.joins(:companion_enrollment_grant)
      .where(account: account, kind: "phone", installation_digest: installation_digest,
        companion_enrollment_grants: { created_by_user_id: user.id })
      .order(:id).last
    latest.present? && latest.revoked_at.present? && latest.revoke_reason.nil?
  end

  # The newest revocation this person had on this installation in any house
  # (removed, signed_out or superseded). Grants opened at or before it are
  # stale and cannot be redeemed.
  def self.latest_revocation_at(user, installation_digest)
    CompanionDevice.joins(:companion_enrollment_grant)
      .where(kind: "phone", installation_digest: installation_digest,
        companion_enrollment_grants: { created_by_user_id: user.id })
      .where.not(revoked_at: nil)
      .maximum(:revoked_at)
  end

  # From native code. Returns the response for the app (device id and
  # credential), or nil for anything it won't redeem.
  def self.redeem!(token, secret, request_id)
    return unless token.is_a?(String) && TOKEN.match?(token) && secret.is_a?(String) && SECRET.match?(secret) &&
      request_id.is_a?(String) && CompanionEnrollmentGrant::REQUEST_ID.match?(request_id)

    grant = CompanionEnrollmentGrant.find_by(token_digest: Digest::SHA256.hexdigest(token), kind: "phone")
    return unless grant && ActiveSupport::SecurityUtils.secure_compare(grant.installation_digest, digest(secret)) &&
      grant.device_request_id == request_id

    attempts = 0
    begin
      attempts += 1
      redeem_grant!(grant)
    rescue ActiveRecord::RecordNotUnique
      # Another grant for this installation and house won the race to create
      # its device; the next attempt finds it and rotates it instead.
      retry if attempts < 2
      nil
    end
  end

  def self.redeem_grant!(grant)
    with_installation_lock(grant.installation_digest) do
      grant.with_lock do
        user = grant.created_by_user
        account = grant.account.reload
        return if account.disabled? || !user.confirmed_memberships.exists?(account_id: account.id)

        if grant.consumed_at
          return unless grant.enrollment_retry_until && grant.enrollment_retry_until > Time.current

          # A lost response is given again only while it is still the
          # device's current credential.
          response = JSON.parse(grant.enrollment_response)
          device = CompanionDevice.find_by(id: CompanionDevice.decode_id(response.fetch("device_id")))
          return unless device&.active? && device.credential_digest == CompanionDevice.digest(response.fetch("device_credential"))

          return response
        end
        return unless grant.expires_at > Time.current

        latest_revoked_at = latest_revocation_at(user, grant.installation_digest)
        return if latest_revoked_at && grant.created_at <= latest_revoked_at
        return if removed_for?(account, user, grant.installation_digest) && !grant.readd?

        credential = CompanionDevice.generate_credential
        device = nil
        CompanionDevice.where(kind: "phone", installation_digest: grant.installation_digest, revoked_at: nil)
          .order(:id).lock.each do |live|
          if live.owner_user_id != user.id
            live.apply_control!("revoke", reason: "superseded")
          elsif live.account_id == account.id
            device = live
          end
        end

        if device
          rotate!(device, credential)
        else
          device = CompanionDevice.create!(account: account, companion_enrollment_grant: grant,
            name: chosen_name(account, user, grant.installation_digest) || grant.name, policy: { "residents" => [] },
            credential_digest: CompanionDevice.digest(credential), grant_revision: 1, kind: "phone",
            offered_capabilities: grant.offered_capabilities, installation_digest: grant.installation_digest)
        end
        response = { "device_id" => device.obfuscated_id, "device_credential" => credential, "kind" => "phone",
          "account_id" => account.to_param, "name" => device.name }
        grant.update!(consumed_at: Time.current,
          enrollment_retry_until: CompanionEnrollmentGrant::ENROLLMENT_RECOVERY_WINDOW.from_now,
          enrollment_response: JSON.generate(response))
        AuditLog.create!(user: user, account: account, auditable: device, action: "companion.phone.enrolled",
          data: { enrollment_grant_id: grant.obfuscated_id, device_id: device.obfuscated_id })
        response
      end
    end
  end

  # The name this person's phone was given on the Computers page before it was signed out or removed,
  # or nil if it still had the one the phone gave itself.
  def self.chosen_name(account, user, installation_digest)
    last = CompanionDevice.joins(:companion_enrollment_grant)
      .where(account: account, kind: "phone", installation_digest: installation_digest,
        companion_enrollment_grants: { created_by_user_id: user.id })
      .order(:id).last
    last.name if last && last.name != last.companion_enrollment_grant.name
  end

  # The same phone signing in again: a new credential, and the old one and
  # its socket stop working.
  def self.rotate!(device, credential)
    device.with_lock do
      device.update!(credential_digest: CompanionDevice.digest(credential), previous_credential_digest: nil,
        session_request_id: nil, session_retry_until: nil, session_response: nil, connection_epoch: nil)
      ActiveRecord.after_all_transactions_commit do
        ActionCable.server.remote_connections.where(current_user: nil, current_app_session: nil,
          current_companion_device: device).disconnect(reconnect: false)
      end
    end
  end
  private_class_method :latest_revocation_at, :redeem_grant!, :chosen_name, :rotate!

end
