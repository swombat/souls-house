# Buys, reconciles and cleans up one Hetzner Cloud server per placement, for
# the installation-admin pilot (#191). No signup, plan enforcement, resident
# moves or scheduler: an admin calls plan!, submit! and reconcile! by hand
# (or through CloudProcurementReconcileJob).
#
# What it protects, and from whom: the house's money from a second order of
# the same server, the house's bookkeeping from a server it has lost track of,
# and residents from a VM being treated as usable before anything has proved
# it can run them. So:
#
# * intent (location, spec, enrollment authority) is committed before HTTP
# * there is exactly one create POST per operation, ever; ambiguity is
#   reconciled against the provider, never retried
# * an empty discovery is not proof of absence, and nothing in the app closes
#   a purchase that might exist: a submitted operation leaves the unresolved
#   set only through a validated provider refusal or verified deletion. No
#   worker, clock or operator action can free its placement for a second order
# * provisioned does not make the placement ready or dispatchable
class CloudProcurement

  class NotAuthorized < StandardError; end
  class NotAllowed < StandardError; end

  Config = Data.define(:image_id, :ssh_key_ids, :locations, :rails_url, :runner_commands, :server_type) do
    # runner_commands turns on the VM runner's command channel (#238). Off
    # unless the credentials say so: a VM ordered without it can report but
    # can never be told to run a resident. server_type is what a VM birth
    # orders (#246); the pilot's admin plan! still names its own.
    def initialize(image_id:, ssh_key_ids:, locations:, rails_url:, runner_commands: false, server_type: "cx23")
      super(image_id:, ssh_key_ids:, locations:, rails_url:, runner_commands: runner_commands == true,
        server_type: server_type.presence || "cx23")
    end

    def self.from_credentials
      settings = Rails.application.credentials.hetzner_cloud || {}
      new(
        image_id: settings[:image_id].presence && Integer(settings[:image_id]),
        ssh_key_ids: Array(settings[:ssh_key_ids]).map { |id| Integer(id) },
        locations: Array(settings[:allowed_locations]).map(&:to_s),
        # The installation's own domain; no default, so an unset one refuses.
        rails_url: ENV["SOULSHOUSE_DOMAIN"].presence&.then { |domain| "https://#{domain}" },
        runner_commands: settings[:runner_commands] == true,
        server_type: settings[:server_type].to_s
      )
    end
  end

  ADMISSION_LOCK = 0x50c5_191
  # A claimed submit that has not sent its POST by this deadline never sends
  # it. A stale worker is then stopped before it buys, not reconciled after.
  SUBMIT_DEADLINE = 2.minutes
  # Provider error codes that mean the create was rejected before anything
  # was bought. Anything else, including an unrecognised 4xx, stays unknown.
  REFUSAL_CODES = %w[
    invalid_input json_error forbidden unauthorized token_readonly not_found
    resource_limit_exceeded resource_unavailable placement_error rate_limit_exceeded
  ].freeze

  def self.from_credentials
    new(client: HetznerCloudClient.from_credentials, config: Config.from_credentials)
  end

  def initialize(client:, config:, minter: RunnerEnrollment, renderer: RunnerUserData, clock: -> { Time.current })
    @client = client
    @config = config
    @minter = minter
    @renderer = renderer
    @clock = clock
  end

  # Fixes location and spec for one purchase. Sends nothing.
  def plan!(placement:, requested_by:, approval_reference:, server_type:)
    require_admin!(requested_by)
    plan_operation!(placement:, requested_by:, approval_reference:, server_type:)
  end

  # The one entry point that buys without an installation admin (#246 slice
  # 5): only for a placement whose birth was durably admitted while "new
  # residents on their own server" was on. It keys on that record and never
  # re-reads the switch, so switching it off cannot strand an admitted birth.
  # The admission already counted this placement against the cap. Audited.
  def plan_for_vm_birth!(placement:)
    placement.reload
    raise NotAllowed, "placement was not admitted as a VM birth" unless placement.vm_birth?
    raise NotAllowed, "placement has cleanup requested" if placement.cleanup_requested?

    requester = placement.birth_requested_by || raise(NotAllowed, "placement has no recorded birth requester")
    # A site admin's own-server choice on a GitHub import admits it whatever
    # the switch says, so its receipt names that choice, not the switch.
    import = placement.kind == "github_import" ? placement.agent.github_resident_import : nil
    chosen = import&.placement == "own_server"
    approval_reference = if chosen
      "github_import:#{import.id}/placement:own_server/agent:#{placement.agent_id}"
    else
      "setting:new_residents_on_vm/agent:#{placement.agent_id}"
    end
    operation = plan_operation!(placement:, requested_by: requester,
      approval_reference:,
      server_type: vm_birth_server_type(placement),
      refuse_if_cleanup_requested: true)
    AuditLog.create!(user: requester, account: placement.agent.account, action: "vm_birth_procurement_planned",
      auditable: operation, data: { "agent_id" => placement.agent_id, "placement_id" => placement.id,
        "admitted_by_setting_at" => placement.admitted_by_setting_at.iso8601, "server_type" => operation.server_type,
        "location" => operation.location, "approval_reference" => approval_reference,
        "github_resident_import_id" => (import.id if chosen) }.compact)
    operation
  end

  # The machine the resident's plan bought (#621): a paid birth has an order
  # naming its plan, and the plan names its machine. A birth the house pays
  # for itself has no order and gets the settings' server type. The provider
  # allowlist still applies at submit.
  def vm_birth_server_type(placement)
    ResidentBirthOrder.where(agent_id: placement.agent_id).order(:id).last&.tier_record&.server_type ||
      @config.server_type
  end

  # Cleanup of a placement whose birth failed or was given up (#246): delete
  # a verified server without an admin, but only when the placement records
  # cleanup intent. A planned operation that never sent anything is closed
  # as refused: nothing was bought.
  # rollback: a VmRollback releasing the server it brought its resident back
  # from (#426). Its placement is local and has no cleanup requested; the
  # attempt's own record admits exactly the purchases it captured.
  def cleanup!(operation, rollback: nil)
    placement = operation.agent_placement
    raise NotAllowed, "this purchase has no placement; an admin releases it" if placement.nil?
    if rollback
      raise NotAllowed, "this rollback does not release that purchase" unless rollback.reload.releases?(operation)
      # Only deletion: reconciling a purchase or a boot would write the
      # server onto a placement that is local now.
      unless %w[provisioned needs_review deleting].include?(operation.reload.state)
        raise NotAllowed, "a rollback releases only a bought server; #{operation.state} needs an operator"
      end
    else
      raise NotAllowed, "placement has no cleanup requested" unless placement.reload.cleanup_requested?
    end

    operation.reload
    case operation.state
    when "planned"
      settle!(operation, "planned", "refused", **CloudProcurementOperation.error_columns("cancelled_before_submit"))
    when "create_in_flight", "unknown", "reconciling", "deleting"
      reconcile!(operation)
    when "provisioned", "needs_review"
      if operation.provider_server_id
        operation.with_lock do
          next unless %w[provisioned needs_review].include?(operation.state)

          operation.transition_to!("deleting", delete_requested_at: now, review_reason: nil)
        end
        send_delete!(operation) if operation.reload.state == "deleting"
      end
    end
    operation.reload
  rescue HetznerCloudClient::Error => e
    operation.update_columns(**CloudProcurementOperation.error_columns(e.code, e), last_reconciled_at: now)
    operation
  end

  private

  def plan_operation!(placement:, requested_by:, approval_reference:, server_type:, refuse_if_cleanup_requested: false)
    raise NotAllowed, "image and SSH keys must be configured" if @config.image_id.nil? || @config.ssh_key_ids.empty?
    raise NotAllowed, "the house domain must be configured" if @config.rails_url.blank?

    CloudProcurementOperation.transaction do
      # Admissions are serialised so concurrent plans see each other's
      # reservations when choosing a location.
      CloudProcurementOperation.connection.execute("SELECT pg_advisory_xact_lock(#{ADMISSION_LOCK})")
      placement.lock!
      # Checked again under the placement lock: cleanup may have been asked
      # for since the check before it.
      raise NotAllowed, "placement has cleanup requested" if refuse_if_cleanup_requested && placement.cleanup_requested?
      unless placement.backend == "hetzner_cloud" && placement.state == "pending" && placement.provider_server_id.nil?
        raise NotAllowed, "placement is not an unprovisioned Hetzner Cloud placement"
      end
      if CloudProcurementOperation.unresolved.exists?(agent_placement_id: placement.id)
        raise NotAllowed, "placement already has an unresolved purchase"
      end

      public_id = "cpo-#{SecureRandom.hex(8)}"
      CloudProcurementOperation.create!(
        agent_placement: placement,
        placement_generation: placement.generation,
        requested_by:,
        public_id:,
        approval_reference:,
        server_type:,
        location: choose_location,
        image_id: @config.image_id,
        ssh_key_ids: @config.ssh_key_ids,
        provider_name: "souls-house-#{public_id}"
      )
    end
  end

  public

  # Fixes location and spec for one spare: a server with no resident on it
  # (SpareServers). The caller holds the admission lock and has counted this
  # purchase against the cap in the same transaction. Sends nothing.
  def plan_spare!(server_type:, location:, approval_reference:)
    raise NotAllowed, "image and SSH keys must be configured" if @config.image_id.nil? || @config.ssh_key_ids.empty?
    raise NotAllowed, "not an approved EU location" unless spare_locations.include?(location.to_s)

    public_id = "cpo-#{SecureRandom.hex(8)}"
    CloudProcurementOperation.create!(purpose: "spare", placement_label: CloudProcurementOperation::SPARE_LABEL,
      public_id:, approval_reference:, server_type:, location:, image_id: @config.image_id,
      ssh_key_ids: @config.ssh_key_ids, provider_name: "souls-house-#{public_id}")
  end

  # Where a spare may be bought: the EU locations this installation allows.
  def spare_locations = CloudProcurementOperation::EU_LOCATIONS & @config.locations

  # Mints enrollment authority, commits create intent, then sends the one
  # create request. Calling it again, concurrently or later, sends nothing.
  # A spare gets no enrollment and no user_data: it is a stock machine that
  # runs nothing until a resident's disk is put on it.
  def submit!(operation)
    enrollment = nil
    user_data = nil
    claimed = operation.with_lock do
      next false unless operation.state == "planned"

      claimed_at = now
      if operation.purpose == "placement"
        enrollment, token = @minter.mint!(placement: operation.agent_placement, operation_id: operation.id, now: now)
        # The plaintext token lives only in this local and the request body.
        user_data = @renderer.render(enrollment:, token:, rails_url: @config.rails_url,
          commands_enabled: @config.runner_commands)
      end
      operation.transition_to!("create_in_flight", create_sent_at: claimed_at)
      true
    end
    return operation unless claimed

    # A worker that stalled after its claim does not send a stale POST.
    if now > operation.create_sent_at + SUBMIT_DEADLINE
      settle!(operation, "create_in_flight", "needs_review", review_reason: "submit_deadline_passed")
      return operation.reload
    end

    begin
      created = @client.create_server_with_action(
        name: operation.provider_name,
        placement_id: operation.provider_placement_label,
        server_type: operation.server_type,
        location: operation.location,
        image: operation.image_id,
        ssh_keys: operation.ssh_key_ids,
        user_data:,
        labels: operation.discovery_labels
      )
    rescue HetznerCloudClient::NameTaken => e
      # Only this operation uses this name, and it only POSTs once.
      settle!(operation, "create_in_flight", "needs_review", **CloudProcurementOperation.error_columns(e.code, e), review_reason: "provider_name_taken")
    rescue HetznerCloudClient::CreateOutcomeUnknown => e
      settle!(operation, "create_in_flight", "unknown", **CloudProcurementOperation.error_columns(e.code, e))
    rescue HetznerCloudClient::Refused, HetznerCloudClient::NotConfigured => e
      # Raised by the client before any request left this process.
      refuse!(operation, enrollment, e)
    rescue HetznerCloudClient::Error => e
      if provider_refusal?(e)
        refuse!(operation, enrollment, e)
      else
        settle!(operation, "create_in_flight", "unknown", **CloudProcurementOperation.error_columns(e.code, e))
      end
    rescue StandardError
      settle!(operation, "create_in_flight", "unknown", **CloudProcurementOperation.error_columns("unexpected_error"))
      raise
    else
      record_created!(operation, created)
    end
    operation.reload
  end

  # Compares the operation with what the provider has and moves it at most one
  # step. Safe to run repeatedly and concurrently; never creates anything.
  def reconcile!(operation)
    operation.reload
    case operation.state
    when "create_in_flight", "unknown" then discover!(operation)
    when "reconciling" then check_boot!(operation)
    when "deleting" then check_deletion!(operation)
    end
    operation.reload
  rescue HetznerCloudClient::Error => e
    # A failed or partial read proves nothing; try again later.
    operation.update_columns(**CloudProcurementOperation.error_columns(e.code, e), last_reconciled_at: now)
    operation
  end

  # Explicit pilot cleanup. Only a server this operation verified can be
  # deleted; the placement is kept, unavailable, never removed.
  def request_delete!(operation, requested_by:)
    require_admin!(requested_by)
    operation.with_lock do
      unless %w[provisioned reconciling needs_review].include?(operation.state) && operation.provider_server_id
        raise NotAllowed, "only an operation with a verified server can be deleted"
      end

      operation.transition_to!("deleting", delete_requested_at: now, review_reason: nil)
    end
    send_delete!(operation)
    operation.reload
  end

  # Deletes the server a move between servers left behind (Agents::ServerMove).
  # The move claimed the release before calling this; only a purchase that a
  # move set aside (no placement, purpose move_source) is ever deleted here.
  def release_move_source!(operation)
    operation.with_lock do
      unless operation.purpose == "move_source" && operation.agent_placement_id.nil?
        raise NotAllowed, "this purchase was not set aside by a move"
      end
      next unless %w[provisioned needs_review].include?(operation.state) && operation.provider_server_id

      operation.transition_to!("deleting", delete_requested_at: now, review_reason: nil)
    end
    send_delete!(operation) if operation.reload.state == "deleting"
    operation.reload
  rescue HetznerCloudClient::Error => e
    operation.update_columns(**CloudProcurementOperation.error_columns(e.code, e), last_reconciled_at: now)
    operation
  end

  private

  def now = @clock.call

  def require_admin!(user)
    raise NotAuthorized, "installation admin required" unless user.is_a?(User) && user.is_site_admin?
  end

  # Only a validated provider refusal releases the reservation.
  def provider_refusal?(error)
    error.status.to_i.between?(400, 499) && error.status.to_i != 408 && REFUSAL_CODES.include?(error.code)
  end

  # Least-reserved approved EU location: placements already hosted there plus
  # unresolved purchases still holding a reservation. Ties go to the fixed
  # order, so the same state always picks the same place.
  def choose_location
    candidates = CloudProcurementOperation::EU_LOCATIONS & @config.locations
    raise NotAllowed, "no approved EU location is configured" if candidates.empty?

    holder = AgentPlacement.where(backend: "hetzner_cloud").where.not(location: nil).where.not(state: "retired")
      .pluck(:id, :location).to_h
    unplaced = []
    CloudProcurementOperation.unresolved.pluck(:agent_placement_id, :location).each do |placement_id, location|
      # A purchase with no placement (a spare) is its own server: each counts.
      placement_id.nil? ? unplaced << location : holder[placement_id] ||= location
    end
    counts = (holder.values + unplaced).tally
    candidates.min_by { |location| [ counts.fetch(location, 0), CloudProcurementOperation::EU_LOCATIONS.index(location) ] }
  end

  # Moves state only if nobody else moved it first.
  def settle!(operation, from, to, **attributes)
    operation.with_lock do
      next false unless operation.state == from

      operation.transition_to!(to, last_reconciled_at: now, **attributes)
      true
    end
  end

  def refuse!(operation, enrollment, error)
    operation.with_lock do
      next unless operation.state == "create_in_flight"

      operation.transition_to!("refused", **CloudProcurementOperation.error_columns(error.code, error), last_reconciled_at: now)
      enrollment&.revoke!(now:)
    end
  end

  def record_created!(operation, created)
    server = created.server
    operation.with_lock do
      unless %w[create_in_flight unknown].include?(operation.state)
        # Defence in depth: a server that arrives for an operation no longer
        # waiting for one is recorded, never dropped.
        if operation.provider_server_id.nil?
          operation.update_columns(provider_server_id: server.id, review_reason: "server_arrived_after_close:#{operation.state}",
            last_reconciled_at: now)
          Rails.logger.error("[cloud_procurement] server #{server.id} arrived for #{operation.public_id} in state #{operation.state}")
        end
        next
      end

      unless matches?(operation, server)
        operation.transition_to!("needs_review", provider_server_id: server.id, review_reason: "created_server_mismatch",
          last_reconciled_at: now)
        next
      end

      operation.transition_to!("reconciling", provider_server_id: server.id, create_action_id: created.action_id,
        ipv4: server.ipv4, ipv6: server.ipv6, **CloudProcurementOperation.error_columns(nil), last_reconciled_at: now)
    end
  end

  def discover!(operation)
    servers = @client.find_by_operation(operation.public_id)
    if servers.size > 1
      settle!(operation, operation.state, "needs_review", review_reason: "multiple_servers_found")
    elsif servers.size == 1
      server = servers.first
      if matches?(operation, server)
        record_created!(operation, HetznerCloudClient::Created.new(server:, action_id: nil, action_status: nil))
      else
        settle!(operation, operation.state, "needs_review", review_reason: "discovered_server_mismatch")
      end
    elsif enrollment_expired?(operation)
      # The token in that request can no longer enroll, and it is never
      # re-minted. A purchase may still exist: an operator decides.
      settle!(operation, operation.state, "needs_review", review_reason: "enrollment_expired_unresolved")
    else
      # Zero matches: still unknown. Not proof that nothing was bought.
      settle!(operation, operation.state, "unknown")
    end
  end

  def check_boot!(operation)
    server = @client.find_server(operation.provider_server_id)
    return settle!(operation, "reconciling", "needs_review", review_reason: "server_missing") if server.nil?
    return settle!(operation, "reconciling", "needs_review", review_reason: "server_mismatch") unless matches?(operation, server)

    return recover_create_action!(operation) if operation.create_action_id.nil?

    action = @client.find_action(operation.create_action_id)
    case action&.status
    when "success"
      server.status == "running" ? provision!(operation, server) : touch!(operation)
    when "running"
      touch!(operation)
    when "error"
      settle!(operation, "reconciling", "needs_review", review_reason: "create_action_failed", **CloudProcurementOperation.error_columns(action.error_code))
    when nil
      settle!(operation, "reconciling", "needs_review", review_reason: "create_action_missing")
    else
      settle!(operation, "reconciling", "needs_review", review_reason: "create_action_unrecognised")
    end
  end

  # A server found by discovery came without its boot action id. Recover it
  # from the server's own history; boot is never inferred from status alone.
  def recover_create_action!(operation)
    actions = @client.create_actions_for(operation.provider_server_id)
    unless actions.size == 1 && actions.first.command == "create_server"
      return settle!(operation, "reconciling", "needs_review", review_reason: "create_action_unverifiable")
    end

    operation.update_columns(create_action_id: actions.first.id, last_reconciled_at: now)
  end

  # The provider confirms the server; the runner may now enroll. The placement
  # learns where it lives but stays pending: provisioned is not ready.
  def provision!(operation, server)
    operation.with_lock do
      next unless operation.state == "reconciling"

      # A spare has no runner and no placement to tell: running is all there
      # is to confirm.
      if operation.spare?
        operation.transition_to!("provisioned", provisioned_at: now, ipv4: server.ipv4, ipv6: server.ipv6,
          last_reconciled_at: now)
        next
      end

      enrollment = operation.runner_enrollment
      if enrollment.nil? || enrollment.revoked_at || now >= enrollment.expires_at
        operation.transition_to!("needs_review", review_reason: "enrollment_unusable", last_reconciled_at: now)
        next
      end

      enrollment.confirm_provider_server!(server.id)
      operation.agent_placement.update!(location: operation.location, provider_server_id: server.id)
      operation.transition_to!("provisioned", provisioned_at: now, ipv4: server.ipv4, ipv6: server.ipv6,
        last_reconciled_at: now)
    end
  end

  def send_delete!(operation)
    result = @client.delete_server(operation.provider_server_id, placement_id: operation.provider_placement_label)
    if result.is_a?(HetznerCloudClient::DeleteAccepted)
      operation.update_columns(delete_action_id: result.action_id, last_reconciled_at: now)
    end
    check_deletion!(operation, resend: false)
  rescue HetznerCloudClient::Refused => e
    settle!(operation, "deleting", "needs_review", review_reason: "delete_refused", **CloudProcurementOperation.error_columns(e.code, e))
  rescue HetznerCloudClient::Error => e
    # Lost or failed response: the server may or may not be going. Reconcile.
    operation.update_columns(**CloudProcurementOperation.error_columns(e.code, e), last_reconciled_at: now)
  end

  # A lost or failed delete is sent again on a later pass, never in a loop.
  def check_deletion!(operation, resend: true)
    server = @client.find_server(operation.provider_server_id)
    if server
      action = operation.delete_action_id && @client.find_action(operation.delete_action_id)
      if resend && (operation.delete_action_id.nil? || action.nil? || action.status == "error")
        return send_delete!(operation)
      end

      return touch!(operation)
    end

    operation.with_lock do
      next unless operation.state == "deleting"

      placement = operation.agent_placement
      if placement && placement.provider_server_id == operation.provider_server_id
        # A ready VM placement must name its server, so once that server is
        # confirmed gone the placement can't stay ready. Cleanup of a healthy
        # resident (request_cleanup! on a ready placement) otherwise failed this
        # validation on every pass and never retired (live check, 2026-10-10).
        attributes = { provider_server_id: nil, location: nil }
        attributes[:state] = "failed" if placement.state == "ready"
        placement.update!(attributes)
      end
      operation.runner_enrollment&.revoke!(now:)
      operation.transition_to!("deleted", deleted_at: now, last_reconciled_at: now)
    end
  end

  def touch!(operation)
    operation.update_columns(last_reconciled_at: now)
  end

  # Intent and enrollment commit together, so a missing enrollment is as
  # unusable as an expired one. A spare never had one: with no token to
  # expire, its uncertainty is bounded by the same lifetime from the send.
  def enrollment_expired?(operation)
    if operation.purpose != "placement"
      return operation.create_sent_at.nil? || now >= operation.create_sent_at + RunnerEnrollment::TOKEN_TTL
    end

    enrollment = operation.runner_enrollment
    enrollment.nil? || now >= enrollment.expires_at
  end

  # Identity and spec, not just a name.
  def matches?(operation, server)
    server.managed? &&
      server.placement_id == operation.provider_placement_label &&
      server.operation_id == operation.public_id &&
      server.name == operation.provider_name &&
      server.server_type == operation.server_type &&
      server.location == operation.location &&
      server.image_id == operation.image_id
  end

end
