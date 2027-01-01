class GithubResidentImportJob < ApplicationJob

  FAILURE_MESSAGE = "Import or runtime setup failed. The existing home was preserved; review setup and approval before retrying.".freeze

  # A run that stopped part-way (a deploy ends the worker, and the queue
  # delivers the job again).
  class Interrupted < StandardError; end

  queue_as :default

  def perform(id)
    request = GithubResidentImport.find(id)
    # Each approval queues one job, so a second delivery that finds the
    # request already provisioning is the first one cut off. It fails like
    # any setup failure, so it can be reviewed and approved again; returning
    # quietly left it provisioning for ever. On its own server provisioning is
    # ProvisionVmAgentJob's to finish.
    raise Interrupted if request.status == "provisioning" && !on_vm?(request.agent)

    # With new residents on their own VM, a new import is admitted to one at
    # import (docs/2026-10-10-vm-imports.md, points 2 and 4), or fails with the
    # reason it can't be (cap, procurement, backups). Nothing is made here.
    # An account that pays per resident can't import one unpaid, even if the
    # request was made before the account started paying.
    if request.agent.nil? && (refusal = new_resident_refusal(request))
      request.with_lock do
        request.update!(status: "failed", last_error: refusal) if request.status == "approved"
      end
      return
    end
    request.with_lock do
      return unless request.status == "approved"
      request.require_approval!
      request.update!(status: "provisioning", last_error: nil)
    end
    # Moved to the main server by a site admin before it ever started
    # (GithubResidentImport#move_to!): brought home once its server is gone,
    # then set up below exactly as a new main-server import is.
    return if on_vm?(request.agent) && request.placement == "main_server" && !bring_home!(request)
    # Already placed on its own VM: retried there, whatever the switch says
    # now, and never on the house.
    return continue_on_vm!(request) if on_vm?(request.agent)

    source = Agents::GithubImportSource.new(request.service_connection, sync_strategy: request.sync_strategy)
    source.with_checkout(branch: request.branch, commit_sha: request.approved_commit_sha) do |root, manifest, sha, branch|
      raise Agents::GithubImportSource::Error, "Reviewed home identity changed" unless
        manifest["identity_id"] == request.portable_home_id && sha == request.commit_sha && branch == request.branch
      agent = request.agent
      unless agent
        # Checked again here, after the checkout: the switch may have gone on
        # while the repository was being fetched, and this is the point where
        # a home would be made on the house.
        if (refusal = new_resident_refusal(request.reload))
          request.update!(status: "failed", last_error: refusal)
          return
        end
        return admit_on_vm!(request, root) if request.own_server?

        owner, repo = request.repository.split("/", 2)
        # Built by id, not through request.build_agent, as on the VM path: a
        # resident the request held unsaved would be autosaved by the
        # rescue's status write, and a resident that can't be saved would
        # then stop the request being marked failed at all.
        agent = request.account.agents.new(github_resident_import_id: request.id, name: request.name, model_id: request.model_id,
          home_profile: "portable_v1", portable_home_id: request.portable_home_id,
          runtime: "provisioning", active: false, paused: true, scheduled_wakes_enabled: false,
          github_repo_owner: owner, github_repo_name: repo, github_repo_url: "https://github.com/#{request.repository}")
        Agents::HostedProvisioning.new(agent: agent, user: request.requested_by).prepare!(started_at: Time.current)
      end
      # The house-owned runtime follows deployments, not repository approval.
      # approved_image records provenance; it is not an execution pin.
      agent.update!(container_image: Agents::Config.default_image)
      request.reload.require_approval!
      volume = Agents::Volume.new(agent)
      # A retry never replaces a populated home. Interrupted seeding requires
      # operator investigation; do not infer completeness from non-emptiness.
      volume.seed_from_directory!(root) unless agent.identity_seeded_at
      agent.update!(identity_seeded_at: Time.current) unless agent.identity_seeded_at
      # A home brought back from its own server kept its reviewed copy until
      # now (bring_home!): the house's seed has succeeded, so it can go.
      agent.import_stages.delete_all if agent.import_stages.exists?
      agent.agent_service_accesses.find_or_create_by!(service_connection: request.service_connection) do |access|
        access.enabled = true
        access.follows_default = false
      end
      sandbox = Agents::Sandbox.new(agent)
      unless sandbox.imported_runtime_trusted?
        agent.update!(active: false, paused: true, runtime: "offline")
        request.update!(status: "needs_runtime_trust", last_error: nil)
        return
      end
      # A resident its owner paused stays paused when its import is approved
      # again. Every pause of ours also makes it inactive.
      paused_by_owner = agent.active? && agent.paused?
      agent.update!(active: true)
      if agent.runtime_ready_at
        raise Agents::Sandbox::SandboxError, "Wait for current execution to finish before changing credentials" if sandbox.active_turn?
        sandbox.recreate!
      else
        sandbox.spawn!
      end
      agent.update!(paused: paused_by_owner, runtime_ready_at: Time.current)
      request.update!(status: "ready")
    end
  rescue StandardError => error
    # Never persist upstream stderr, tokens or arbitrary exception text.
    if request
      # Read afresh: nothing half-built in this run is carried into the write
      # that marks the request failed.
      request.reload
      begin
        request.agent&.update!(active: false, paused: true)
      rescue StandardError => agent_error
        Rails.logger.error("GitHub resident import #{id}: resident not paused after failure (#{agent_error.class})")
      end
      request.update!(status: "failed", last_error: failure_message(request, error))
    end
    Rails.logger.error("GitHub resident import #{id} failed (#{error.class})")
    raise
  end

  private

  NAME_INDEX = "index_agents_on_account_id_and_name".freeze

  # The one failure a person can act on from its own sentence: this
  # import's resident refused only because its name is taken, which a name
  # taken between the check below and the save still reaches: as a Rails
  # validation, or, when the other resident commits after that validation
  # and before the insert, as the name index itself (Mira, #1298). Matched on
  # structured errors, never on exception text; anything else, an Agent with
  # a second error or another unique index included, keeps the general
  # message (#711).
  def failure_message(request, error)
    return name_index_message(request, error) if error.is_a?(ActiveRecord::RecordNotUnique)
    return FAILURE_MESSAGE unless error.is_a?(ActiveRecord::RecordInvalid)

    record = error.record
    return FAILURE_MESSAGE unless record.is_a?(Agent) && record.github_resident_import_id == request.id &&
      record.name == request.name
    details = record.errors.details
    return FAILURE_MESSAGE unless details.keys == [ :name ] && details[:name].all? { |detail| detail[:error] == :taken }

    request.name_holder_error || FAILURE_MESSAGE
  end

  def name_index_message(request, error)
    cause = error.cause
    return FAILURE_MESSAGE unless defined?(PG::UniqueViolation) && cause.is_a?(PG::UniqueViolation) &&
      cause.result&.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME) == NAME_INDEX

    request.name_holder_error || FAILURE_MESSAGE
  end

  # Why a request with no resident yet can't make one now. A retry for a
  # resident already created is never refused here.
  def new_resident_refusal(request)
    # A home held in another account fails like any setup failure, so the
    # requester learns nothing about who holds it.
    request.home_holder_error || (FAILURE_MESSAGE if request.home_held_elsewhere?) || request.name_holder_error ||
      Billing::BirthGate.import_refusal(request.account) || request.placement_refusal
  end

  def on_vm?(agent) = agent&.placement&.kind == "github_import"

  BRING_HOME_WAITING = "Its own server is still being released. Retry activation in a minute.".freeze

  # A never-started import a site admin moved to the main server. Only once
  # VmCleanupJob has retired its placement (the server deleted, its slot
  # freed) does the placement become local at the next generation, as
  # Agents::VmMigration#return_to_house! does; the staged reviewed home is
  # kept until the house's seed succeeds, in case the approved revision can't
  # be fetched again (Mira, #1109). The VM-derived container name
  # and runtime are then cleared and the house's own provisioning prepares
  # them, so the local ownership check (Agents::Resources#validate!) sees
  # this house's names on a namespaced house too (Mira, #1109). Returns
  # false, with the request waiting for another retry, when it can't yet.
  def bring_home!(request)
    placement_id = request.agent.placement.id
    result = ProvisionVmAgentJob.exclusively(placement_id) do
      AgentPlacement.transaction do
        agent = Agent.lock.find(request.agent.id)
        placement = AgentPlacement.lock.find(placement_id)
        next :wait unless placement.backend == "hetzner_cloud" && placement.kind == "github_import" &&
          placement.state == "retired" && agent.runtime_ready_at.nil? && agent.identity_seeded_at.nil?

        placement.update!(backend: "local", kind: nil, state: "ready", generation: placement.generation + 1,
          house_runtime_ready_at: nil, admitted_by_setting_at: nil, birth_deadline_at: nil, birth_requested_by: nil,
          cleanup_requested_at: nil, cleanup_reason: nil, first_backup_command_id: nil, provider_server_id: nil,
          location: nil, runtime_endpoint: nil, seeded_at: nil, carry: nil)
        agent.update_columns(container_name: nil, sandbox_host: nil, endpoint_url: nil, runtime: "provisioning",
          active: false, paused: true, health_state: "unknown", sandbox_last_error: nil, sandbox_last_error_at: nil,
          updated_at: Time.current)
        Agents::HostedProvisioning.new(agent: agent.reload, user: request.requested_by).prepare!(started_at: Time.current)
        AuditLog.create!(action: "github_import_brought_home", user: request.approved_by, account: agent.account,
          auditable: agent, data: { "github_resident_import_id" => request.id, "placement_id" => placement.id,
            "generation" => placement.generation })
        :home
      end
    end
    # Read afresh, so nothing below sees the VM placement it had.
    return request.agent.reload && true if result == :home

    request.update!(status: "needs_runtime_trust", last_error: BRING_HOME_WAITING)
    false
  end

  # A new import on its own VM. The reviewed checkout is packed now, outside
  # the admission lock; the resident, its placement and its staged home are
  # committed together under it. The server is bought, seeded, trust-checked
  # and started by ProvisionVmAgentJob. Nothing touches a house volume or
  # sandbox.
  def admit_on_vm!(request, root)
    begin
      packed = Agents::GithubImportStage.pack(root)
    rescue Agents::GithubImportStage::Error => error
      request.update!(status: "failed", last_error: error.message)
      return
    end
    owner, repo = request.repository.split("/", 2)
    # Built by id, not through request.build_agent: the request must never
    # hold an unsaved resident it could autosave outside admission (a
    # refusal's status write, the failure rescue below), which a later
    # approval would then find already made and take to the house (Mira's
    # review of #531). Only admit! saves it.
    agent = request.account.agents.new(github_resident_import_id: request.id, name: request.name, model_id: request.model_id,
      home_profile: "portable_v1", portable_home_id: request.portable_home_id,
      runtime: "provisioning", active: false, paused: true, scheduled_wakes_enabled: false,
      github_repo_owner: owner, github_repo_name: repo, github_repo_url: "https://github.com/#{request.repository}")
    begin
      Agents::VmBirthPolicy.current.admit!(agent:, requested_by: request.approved_by, kind: "github_import",
        chosen: request.placement == "own_server") do
        Agents::GithubImportStage.persist!(agent, packed)
      end
    rescue Agents::VmBirthPolicy::Refused => refused
      request.reload.update!(status: "failed", last_error: refused.message)
      return
    end
    request.reload
    Agents::HostedProvisioning.new(agent:, user: request.requested_by).prepare!(started_at: Time.current)
    agent.agent_service_accesses.find_or_create_by!(service_connection: request.service_connection) do |access|
      access.enabled = true
      access.follows_default = false
    end
    ProvisionVmAgentJob.perform_later(agent.id)
  end

  # An import already on its own VM, approved again or retried after runtime
  # trust was granted. A live server gets a fresh trust check (the operator
  # grants trust on Chaos's own screen there); a released one is admitted
  # again at its next generation, from the same staged home, under the same
  # checks as the first time. The staged home is never replaced: as on the
  # house, a retry never reseeds a home.
  def continue_on_vm!(request)
    agent = request.agent
    placement = agent.placement
    case placement.state
    when "pending", "ready"
      if agent.runtime_ready_at.present?
        # Ready and approved again: as on the house, trust is checked again
        # before the runtime is refreshed with the newly approved values.
        # ProvisionVmAgentJob carries it on; it never fails or cleans up a
        # ready resident's server.
        begin
          agent.update!(container_image: Agents::Config.default_image)
          Agents::RemoteRuntime.check_runtime_trust!(agent)
        rescue Agents::RemoteRuntime::Unavailable => e
          request.update!(status: "failed", last_error: "Its server could not be asked to check runtime trust: #{e.message}".first(1000))
          return
        end
      else
        recheck_trust!(agent, placement)
      end
    else
      begin
        Agents::VmBirthPolicy.current.admit_import!(placement:, requested_by: request.approved_by)
      rescue Agents::VmBirthPolicy::Refused => refused
        request.update!(status: "failed", last_error: refused.message)
        return
      end
      agent.update_columns(runtime: "provisioning", health_state: "unknown", sandbox_last_error: nil, sandbox_last_error_at: nil)
    end
    ProvisionVmAgentJob.perform_later(agent.id)
  end

  # Only a finished check that did not say trusted is asked again; one in
  # flight is left to answer, and a server not yet enrolled gets its first
  # check from ProvisionVmAgentJob.
  def recheck_trust!(agent, placement)
    last = RunnerCommand.where(agent_placement_id: placement.id, kind: "check_runtime_trust",
      generation: placement.generation).order(:id).last
    return if last.nil? || %i[pending trusted].include?(Agents::RemoteRuntime.runtime_trust_outcome(last))

    Agents::RemoteRuntime.check_runtime_trust!(agent)
  rescue Agents::RemoteRuntime::Unavailable => e
    Rails.logger.warn("[github_import] agent=#{agent.id} trust re-check not sent now: #{e.message}")
  end

end
