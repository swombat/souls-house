class CompanionDevice < ApplicationRecord

  include ObfuscatesId
  include CompanionDevice::Pocket
  include CompanionDevice::Phone

  CREDENTIAL_PREFIX = "shcd_".freeze
  RECOVERY_WINDOW = 60.seconds
  CONTROLS = %w[pause resume revoke].freeze

  class InvalidCredential < StandardError; end
  class Paused < StandardError; end
  class RetryConflict < StandardError; end
  class AboveCeiling < StandardError; end

  # What a resident may be allowed on a computer besides folders.
  POWERS = %w[execute desktop browser].freeze
  ACCESS_RANK = { "off" => 0, "read" => 1, "write" => 2 }.freeze

  belongs_to :account
  belongs_to :companion_enrollment_grant
  has_many :companion_cable_tickets, dependent: :delete_all

  encrypts :session_response
  attr_readonly :account_id, :companion_enrollment_grant_id

  validates :name, presence: true, length: { maximum: 100 }
  validates :credential_digest, presence: true, uniqueness: true
  validates :grant_revision, numericality: { only_integer: true, greater_than: 0 }
  validate :grant_account_matches, on: :create

  # What the Computers page shows. A change to any of these tells an open
  # page to reload, so "Offline" doesn't outlive the gap after a change.
  STATUS_COLUMNS = %w[name connection_epoch paused revoked_at policy grant_revision ceiling_reported_at
    execute_lifecycle_accepted mic_enabled camera_enabled].freeze
  # Why a device stopped: nil is a person's removal (and everything revoked
  # before reasons were kept). A phone removed that way stays removed until
  # its person adds it again on purpose (PhoneEnrollment).
  REVOKE_REASONS = %w[superseded signed_out].freeze
  after_commit :refresh_computer_status, if: -> { (saved_changes.keys & STATUS_COLUMNS).any? }

  def self.generate_credential
    "#{CREDENTIAL_PREFIX}#{SecureRandom.urlsafe_base64(32)}"
  end

  def self.digest(value)
    Digest::SHA256.hexdigest(value)
  end

  # Who may change this computer: an owner or admin of the account, or the
  # member who added it (the person who asked for its pairing code). It is
  # their machine, and the Mac's own ceiling still bounds what they can widen.
  # Account roles only: the website adds its own site-admin exception, the API
  # does not (Mira, #1065).
  def manageable_by?(user)
    return false unless user

    membership = user.confirmed_memberships.find_by(account_id: account_id)
    return false unless membership

    membership.admin? || companion_enrollment_grant.created_by_user_id == user.id
  end

  def self.credential?(value)
    value.is_a?(String) && value.match?(/\Ashcd_[A-Za-z0-9_-]{43}\z/)
  end

  # Previous credentials are NOT general device authority. Only create_session!
  # accepts them, only to recover the exact previous response.
  def self.authenticate(value)
    return unless credential?(value)

    device = find_by(credential_digest: digest(value), revoked_at: nil)
    device if device&.active?
  end

  def active?
    # A phone acts for its person only while they still belong to the house.
    !paused? && ticket_authenticatable?
  end

  def ticket_authenticatable?
    revoked_at.nil? && !account.reload.disabled? && (!phone? || owner_still_member?)
  end

  # The owner's pause, resume or revoke, from the API or the Computers page.
  # Pause and revoke cancel active work and drop the connection. The block
  # runs inside the lock, so the caller's audit row commits with the change.
  def apply_control!(control, reason: nil, &block)
    raise ArgumentError, "unknown control" unless CONTROLS.include?(control)

    if control == "revoke"
      with_phone_installation_lock { apply_control_locked!(control, reason: reason, &block) }
    else
      apply_control_locked!(control, reason: reason, &block)
    end
  end

  # The name people and residents see. The enrolment grant keeps the one the
  # device gave itself; nothing finds a device by its name, so this touches
  # neither its authority nor work already running.
  def rename!(new_name, actor:)
    raise ArgumentError, "name required" unless new_name.is_a?(String) && !new_name.match?(/[[:cntrl:]]/)

    new_name = new_name.strip
    with_lock do
      raise ArgumentError, "device revoked" if revoked_at
      before = name
      return false if before == new_name

      update!(name: new_name)
      AuditLog.create!(user: actor, account: account, auditable: self, action: "companion.device.renamed",
        data: { device_id: obfuscated_id, before: before, after: new_name })
      true
    end
  end

  # The owner's switch for one resident's execute/desktop/browser authority on an
  # enrolled device. Volumes are not changed here. The revision bump makes
  # every in-flight operation undeliverable; active ones are cancelled. The
  # device's own local ceiling, scope and switch still apply on top.
  #
  # A nil flag means "leave it as it is": the current value is read under
  # the lock, so a caller that changes one permission (the Computers page)
  # can never write back a stale value for the others.
  def change_resident_authority!(resident_id:, actor:, execute: nil, desktop: nil, browser: nil)
    changes = { "execute" => execute, "desktop" => desktop, "browser" => browser }.compact
    raise ArgumentError, "nothing to change" if changes.empty?
    raise ArgumentError, "booleans required" unless changes.values.all? { |f| [ true, false ].include?(f) }

    with_lock do
      raise ArgumentError, "device revoked" if revoked_at
      residents = policy.fetch("residents").map(&:dup)
      resident = residents.find { |r| r["id"] == resident_id }
      raise ArgumentError, "resident not on this device" unless resident
      before = POWERS.index_with { |power| resident[power] == true }
      after = before.merge(changes)
      return false if before == after

      # normalize_policy drops an optional power that is false.
      resident.merge!(after)
      next_policy = CompanionEnrollmentGrant.normalize_policy(account, { "residents" => residents })
      update!(policy: next_policy, grant_revision: grant_revision + 1)
      AuditLog.create!(user: actor, account: account, auditable: self, action: "companion.device.authority_changed",
        data: { device_id: obfuscated_id, resident_id: resident_id, before: before, after: after,
          grant_revision: grant_revision })
      stop_work_under_old_policy!
      true
    end
  end

  # Adds a resident who wasn't chosen when this computer was paired (often one
  # born since), with everything off. Chrome and apps can then be turned on
  # here. The computer reconnects, and from companion v0.7.3 allows them what
  # everyone on its own list has; an older one refuses them commands and
  # folders: see unknown_locally?.
  def add_resident!(agent:, actor:)
    raise ArgumentError, "computers only" if phone? || pocket?

    with_lock do
      raise ArgumentError, "device revoked" if revoked_at
      residents = policy.fetch("residents")
      return false if residents.any? { |r| r["id"] == agent.to_param }

      entry = { "id" => agent.to_param, "volumes" => [], "execute" => false }
      next_policy = CompanionEnrollmentGrant.normalize_policy(account, { "residents" => residents + [ entry ] })
      update!(policy: next_policy, grant_revision: grant_revision + 1)
      AuditLog.create!(user: actor, account: account, auditable: self, action: "companion.device.resident_added",
        data: { device_id: obfuscated_id, resident_id: agent.to_param, grant_revision: grant_revision })
      stop_work_under_old_policy!
      true
    end
  end

  # The owner's change to one folder for one resident: off, read or write.
  # Every other folder and each power (POWERS) are read under the lock
  # and kept, so a stale page can only change the folder it names.
  #
  # Widening (off to read, anything to write) must stay within the ceiling
  # the companion last reported, and is refused when there is no report.
  # That is a consistency rule, not authority: the report can be stale, and
  # the companion checks every request against its own ceiling. Narrowing is
  # always allowed, including a grant whose folder the report no longer has.
  def change_resident_volume!(resident_id:, volume:, access:, actor:)
    raise ArgumentError, "access must be off, read or write" unless ACCESS_RANK.key?(access)
    raise ArgumentError, "volume required" unless volume.is_a?(String) && volume.present?

    with_lock do
      raise ArgumentError, "device revoked" if revoked_at
      residents = policy.fetch("residents").map { |r| r.merge("volumes" => r.fetch("volumes").map(&:dup)) }
      resident = residents.find { |r| r["id"] == resident_id }
      raise ArgumentError, "resident not on this device" unless resident
      grant = resident["volumes"].find { |v| v["volume"] == volume }
      before = grant ? grant["access"] : "off"
      return false if before == access

      if ACCESS_RANK.fetch(access) > ACCESS_RANK.fetch(before)
        allowed = ceiling_access(resident_id, volume)
        raise AboveCeiling, "above the reported ceiling" if allowed.nil? || ACCESS_RANK.fetch(access) > ACCESS_RANK.fetch(allowed)
      end

      if access == "off"
        resident["volumes"].delete(grant)
      elsif grant
        grant["access"] = access
      else
        resident["volumes"] << { "volume" => volume, "access" => access }
      end
      next_policy = CompanionEnrollmentGrant.normalize_policy(account, { "residents" => residents })
      update!(policy: next_policy, grant_revision: grant_revision + 1)
      AuditLog.create!(user: actor, account: account, auditable: self, action: "companion.device.volume_changed",
        data: { device_id: obfuscated_id, resident_id: resident_id, volume: volume, before: before, after: access,
          grant_revision: grant_revision })
      stop_work_under_old_policy!
      true
    end
  end

  # The companion's report of its local ceiling, from the connection that
  # holds `epoch`. It replaces the previous report whole; a report from a
  # connection that is no longer current, or one that doesn't validate, is
  # dropped. Only residents enrolled on this device are kept, and only volume
  # keys and access. Returns true when stored. Grants are never changed here.
  #
  # A Mac also says whether its person has turned on "Let residents run
  # commands on this Mac". Only a literal true or false is kept; anything else,
  # including a report without it (Linux, an older companion), stores nil, so
  # a value from an earlier connection is never carried over. Display only.
  def record_ceiling_report!(epoch:, claimed_epoch:, ceiling:, execute_lifecycle_accepted: nil)
    with_lock do
      return false unless revoked_at.nil? && epoch.present? && connection_epoch == epoch && claimed_epoch == epoch

      report = normalize_ceiling_report(ceiling)
      return false unless report

      accepted = execute_lifecycle_accepted if [ true, false ].include?(execute_lifecycle_accepted)
      update!(reported_ceiling: report, ceiling_reported_at: Time.current, ceiling_epoch: epoch,
        execute_lifecycle_accepted: accepted)
      true
    end
  end

  # True only when the computer's current connection reported, explicitly,
  # that run-commands is off locally — either computer-wide
  # (`execute_lifecycle_accepted == false`) or, when `resident_id` is given,
  # for that resident in a per-resident reported ceiling (`execute == false`).
  # Not knowing (no report from this connection, offline, an older companion)
  # is false here, so the page says nothing rather than something stale.
  def commands_off_locally?(resident_id = nil)
    return false unless connection_epoch.present? && ceiling_epoch == connection_epoch
    return true if execute_lifecycle_accepted == false
    return false if resident_id.blank?

    resident = reported_ceiling&.fetch("residents", nil)&.find { |r| r["id"] == resident_id }
    resident&.fetch("execute", nil) == false
  end

  # True when this resident isn't on the computer's own list, so it will refuse
  # them commands and folders whatever the house grants: it hasn't connected
  # since they were added, or its companion is older than v0.7.3. The list is
  # what the computer last reported or, if it never has, what it was paired
  # with. It holds while the computer is offline or reconnecting (Mira, #1457).
  def unknown_locally?(resident_id)
    list = reported_ceiling || companion_enrollment_grant.policy
    list.fetch("residents").none? { |r| r["id"] == resident_id }
  end

  # The access the last report allows, or nil when there is no report or it
  # doesn't mention this resident.
  def ceiling_access(resident_id, volume)
    resident = reported_ceiling&.fetch("residents")&.find { |r| r["id"] == resident_id }
    return unless resident

    resident.fetch("volumes").find { |v| v["volume"] == volume }&.fetch("access") || "off"
  end

  def revoke!(actor: nil, reason: nil)
    raise ArgumentError, "unknown revoke reason" unless reason.nil? || REVOKE_REASONS.include?(reason)

    with_phone_installation_lock do
      with_lock do
        return if revoked_at

        update!(revoked_at: Time.current, revoke_reason: reason, connection_epoch: nil, previous_credential_digest: nil,
          session_response: nil, session_request_id: nil, session_retry_until: nil)
        clear_phone_location_share!
        AuditLog.create!(user: actor, account: account, auditable: self, action: "companion.device.revoked",
          data: { device_id: obfuscated_id, reason: reason }.compact)
      end
    end
  end

  # Serialise phone revocations on the same installation-level advisory lock
  # that PhoneEnrollment takes before reading or changing bindings, always
  # acquired before any row lock on the device.
  def with_phone_installation_lock(&block)
    if phone? && installation_digest.present?
      PhoneEnrollment.with_installation_lock(installation_digest, &block)
    else
      yield
    end
  end

  # Serialize rotations. During recovery, even a new current credential cannot
  # start another rotation with a different request ID: that would silently
  # destroy the outstanding retry's recoverability. Conflicts never revoke.
  def self.create_session!(value, request_id, capabilities: nil)
    raise InvalidCredential unless credential?(value)
    raise ArgumentError, "request_id must be 1-128 safe characters" unless request_id.is_a?(String) &&
      CompanionEnrollmentGrant::REQUEST_ID.match?(request_id)

    supplied_digest = digest(value)
    device = where(credential_digest: supplied_digest).or(where(previous_credential_digest: supplied_digest)).first
    raise InvalidCredential unless device

    response = device.with_lock do
      raise InvalidCredential unless device.revoked_at.nil? && !device.account.reload.disabled?

      current = ActiveSupport::SecurityUtils.secure_compare(device.credential_digest, supplied_digest)
      previous = device.previous_credential_digest == supplied_digest
      raise InvalidCredential unless current || previous

      recovering = device.session_retry_until && device.session_retry_until > Time.current
      if previous && !recovering
        AuditLog.create!(account: device.account, auditable: device, action: "companion.device.stale_credential",
          data: { device_id: device.obfuscated_id })
        # Refuse outside this transaction, or raising would roll back the audit.
        next nil
      end
      raise InvalidCredential unless current || device.session_request_id == request_id
      if recovering
        if device.session_request_id == request_id &&
            (current || previous)
          return JSON.parse(device.session_response)
        end
        raise Paused if device.paused?
        raise RetryConflict if current
      end
      raise InvalidCredential unless current
      raise Paused if device.paused?
      # Don't reuse a completed request ID for a fresh rotation.
      raise RetryConflict if device.session_request_id == request_id

      next_credential = generate_credential
      ticket_value, ticket = CompanionCableTicket.issue!(device)
      response = {
        "device_id" => device.to_param, "device_credential" => next_credential,
        "cable_ticket" => ticket_value, "policy" => device.policy,
        "revision" => device.grant_revision, "expires_at" => ticket.expires_at.iso8601(3)
      }
      updates = {
        previous_credential_digest: device.credential_digest,
        credential_digest: digest(next_credential), session_request_id: request_id,
        session_retry_until: RECOVERY_WINDOW.from_now, session_response: JSON.generate(response)
      }
      if device.phone? && capabilities.is_a?(Array)
        offered = capabilities.map(&:to_s).uniq & PhoneEnrollment::CAPABILITIES
        if offered.any?
          updates[:offered_capabilities] = offered
          device.clear_phone_location_share! unless offered.include?("location")
        end
      end
      device.update!(updates)
      response
    end
    raise InvalidCredential unless response

    response
  end

  # A computer writes its new credential to disk before it uses the ticket that
  # came with it (runOnce in the companion's client.go, in every release). So
  # the ticket coming back proves this rotation arrived, and the stored answer
  # that would let the computer retry it has done its job. Left in place, it
  # refused the reconnect that follows a permission change for the rest of
  # RECOVERY_WINDOW: a computer whose Chrome access had just been turned on
  # went offline. Only the current rotation's own ticket settles it: a late
  # ticket from an earlier one says nothing about this one (Mira, YQvVyx).
  # The caller holds the device lock.
  def settle_session!(ticket)
    return unless session_response.present?

    issued = JSON.parse(session_response)["cable_ticket"].to_s
    return unless ActiveSupport::SecurityUtils.secure_compare(issued, ticket)

    update!(session_response: nil, session_retry_until: nil)
  end

  # Issues a fresh one-use ActionCable ticket for a device holding the current
  # credential without rotating it (for example, during the 60-second session
  # recovery window). Never accepts previous credentials.
  def self.issue_ticket!(value, capabilities: nil)
    raise InvalidCredential unless credential?(value)

    supplied_digest = digest(value)
    device = find_by(credential_digest: supplied_digest, revoked_at: nil)
    raise InvalidCredential unless device

    device.with_lock do
      device.reload
      raise InvalidCredential unless device.ticket_authenticatable?
      raise InvalidCredential unless ActiveSupport::SecurityUtils.secure_compare(device.credential_digest, supplied_digest)
      raise Paused if device.paused?

      if device.phone? && capabilities.is_a?(Array)
        offered = capabilities.map(&:to_s).uniq & PhoneEnrollment::CAPABILITIES
        if offered.any? && offered != device.offered_capabilities
          device.update!(offered_capabilities: offered)
          device.clear_phone_location_share! unless offered.include?("location")
        end
      end

      ticket_value, ticket = CompanionCableTicket.issue!(device)
      {
        "device_id" => device.to_param,
        "cable_ticket" => ticket_value,
        "expires_at" => ticket.expires_at.iso8601(3)
      }
    end
  end

  private

  def apply_control_locked!(control, reason: nil)
    device = self
    with_lock do
      if control == "revoke"
        revoke!(reason: reason)
      else
        # A pause also ends the live connection's epoch, so nothing already
        # queued for that socket is sent after it (CompanionChannel#relay).
        control == "pause" ? update!(paused: true, connection_epoch: nil) : update!(paused: false)
      end
      end_pocket_submission! unless control == "resume"
      cancel_active_phone_requests! unless control == "resume"
      unless control == "resume"
        CompanionOperation.where(companion_device: self, state: CompanionOperation::ACTIVE_STATES)
          .update_all(state: "cancelled", outcome: "changed")
        ActiveRecord.after_all_transactions_commit do
          CompanionChannel.broadcast_to(device, { type: control })
          ActionCable.server.remote_connections.where(current_user: nil, current_app_session: nil,
            current_companion_device: device).disconnect(reconnect: false)
        end
      end
      yield if block_given?
    end
  end

  def refresh_computer_status
    ComputerStatus.refresh!(account)
  end

  # Work already running on the device holds the old policy. Active
  # operations are cancelled here; dropping the connection cancels what is
  # running there (the companion drains its process workers on connection
  # exit) and it reconnects under the new revision.
  def stop_work_under_old_policy!
    active = CompanionOperation.where(companion_device: self, state: CompanionOperation::ACTIVE_STATES)
    CompanionOperationInput.where(companion_operation_id: active.select(:id)).delete_all
    active.update_all(state: "cancelled", outcome: "changed")
    device = self
    ActiveRecord.after_all_transactions_commit do
      ActionCable.server.remote_connections.where(current_user: nil, current_app_session: nil,
        current_companion_device: device).disconnect(reconnect: true)
    end
  end

  def normalize_ceiling_report(value)
    return unless value.is_a?(Hash) && value.keys == [ "residents" ] && value["residents"].is_a?(Array) &&
      value["residents"].size <= 128

    enrolled = policy.fetch("residents").map { |r| r["id"] }
    seen = []
    total = 0
    residents = value["residents"].filter_map do |resident|
      return unless resident.is_a?(Hash)

      keys_sorted = resident.keys.sort
      return unless (keys_sorted == %w[id volumes] || keys_sorted == %w[execute id volumes]) &&
        resident["id"].is_a?(String) && !seen.include?(resident["id"]) &&
        resident["volumes"].is_a?(Array) && resident["volumes"].size <= 128
      return if resident.key?("execute") && ![ true, false ].include?(resident["execute"])

      seen << resident["id"]
      keys = []
      volumes = resident["volumes"].map do |grant|
        return unless grant.is_a?(Hash) && grant.keys.sort == %w[access volume] && %w[read write].include?(grant["access"])

        key = grant["volume"]
        return unless key.is_a?(String) && key.bytesize.between?(1, 128) && !key.match?(/[[:cntrl:]]/) && !keys.include?(key)

        keys << key
        { "volume" => key, "access" => grant["access"] }
      end
      next unless enrolled.include?(resident["id"])

      total += volumes.size
      return if total > 128

      entry = { "id" => resident["id"], "volumes" => volumes }
      entry["execute"] = resident["execute"] if resident.key?("execute")
      entry
    end
    { "residents" => residents }
  end

  def grant_account_matches
    unless companion_enrollment_grant&.account_id == account_id
      errors.add(:companion_enrollment_grant, "must belong to this account")
    end
  end

end
