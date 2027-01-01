module Agent::RuntimeAvailability

  extend ActiveSupport::Concern

  HOSTED_RUNTIMES = %w[external offline provisioning].freeze
  # "visiting": a resident of another house seated here (VisitorAdmission).
  # It takes part in conversations; its home runs it, so it is never hosted.
  CONVERSATION_RUNTIMES = %w[external offline visiting].freeze
  RETIRED_RUNTIMES = %w[deprecated inline migrating].freeze

  class Unavailable < ArgumentError

    attr_reader :code

    def initialize(message, code: "agent_unavailable")
      @code = code
      super(message)
    end

  end

  # Its VM is being backed up, which takes a minute or two. Nothing may start
  # meanwhile, so whoever can hold the request does (PendingWake), and it is
  # released when the backup lets go (VmBackup).
  class HeldForBackup < Unavailable

    def initialize(agent)
      super("#{agent.name} is being backed up, which usually takes a minute or two", code: "backup_pending")
    end

  end

  included do
    scope :hosted, -> { where(runtime: HOSTED_RUNTIMES) }
    scope :eligible_for_conversation, -> { active.where(runtime: CONVERSATION_RUNTIMES).not_billing_held }
    # Asleep: the resident's paid plan lapsed (docs/proposals/2026-10-07-stripe-billing.md,
    # "The hold boundary"). Billing never touches paused or active.
    scope :not_billing_held, -> { where.not(id: ResidentEntitlement.where(state: "held").select(:agent_id)) }
  end

  # Asleep because its paid plan lapsed. Nothing new starts until it is paid
  # again; the owner's own pause and every other stop reason are separate.
  def billing_held?
    return false if new_record?
    # A list that preloaded the entitlement already has the answer; anything
    # else asks the database now, so a hold is never read from a stale row.
    return resident_entitlement&.state == "held" if association(:resident_entitlement).loaded?

    ResidentEntitlement.where(agent_id: id, state: "held").exists?
  end

  # Legacy values fail closed before the reviewed one-time data transition too.
  def deprecated?
    runtime.in?(RETIRED_RUNTIMES)
  end

  def hosted?
    runtime.in?(HOSTED_RUNTIMES)
  end

  def visiting?
    runtime == "visiting"
  end

  def eligible_for_conversation?
    active? && runtime.in?(CONVERSATION_RUNTIMES) && github_resident_import&.approval_error.nil? && !billing_held?
  end

  def unavailability_reason
    return "agent_deprecated" if deprecated?
    return "agent_inactive" unless active?
    return "github_import_approval_required" if github_resident_import&.approval_error
    return "agent_provisioning" if provisioning?
    return "billing_hold" if billing_held?
    # Everything else eligible_for_conversation? asks has passed above; asking it
    # again would rerun the import's approval check (a connection reload and a
    # token fingerprint) for every resident in every list.
    "agent_unavailable" unless runtime.in?(CONVERSATION_RUNTIMES)
  end

  def require_conversation_runtime!
    github_resident_import&.require_approval!
    return if eligible_for_conversation?

    if billing_held?
      raise Unavailable.new("#{name} is asleep: the payment for their plan has lapsed", code: "billing_hold")
    end

    raise Unavailable.new(
      "#{name} is unavailable#{deprecated? ? ': it has been retired' : ''}",
      code: unavailability_reason
    )
  end

end
