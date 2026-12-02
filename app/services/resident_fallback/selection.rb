# Paid models a conversation can select (jNyPne): a model from
# ResidentFallback::Models chosen for a seat, paid per call by the account's
# own OpenRouter key at API rates, not by the subscription. It reuses #690's
# ledger, its reservation lock and its cap (one budget, shared with the
# automatic fallback), never its hop: a selected paid model is the model the
# person asked for, not a stand-in for one that ran out.
#
# Its own consent: the owner's paid-selection opt-in on the fallback policy,
# separate from the fallback's `enabled`. Either can be on without the other;
# neither stands in for the other.
#
# Manual only: it answers a person's turn in a conversation, never a rhythm,
# a resident's handoff, a commitment or any other wake (checked at dispatch
# and again by the gateway on every call).
module ResidentFallback
  module Selection

    PREFIX = "paid/".freeze
    LANE_INFIX = "-paid-".freeze
    # A paid turn has to be a person's: every wake source the run carries is
    # a person's (WakeProvenance), none a resident's, a schedule's or unknown.
    HUMAN_WAKE_SOURCES = %w[human].freeze
    MAX_MODELS = 4

    module_function

    def model_id_for(base_id) = "#{PREFIX}#{base_id}"

    def paid_model?(model_id) = model_id.to_s.start_with?(PREFIX)

    def base_id(model_id) = model_id.to_s.delete_prefix(PREFIX)

    def label(model_id) = "#{Models.label(base_id(model_id))} (paid per use)"

    # Why the agent can't run on a paid model now, or nil. Read for the
    # choices list, at dispatch and (under the policy lock) at admission.
    def problem(agent, model_id = nil)
      return "is not available on this house" unless Setting.instance.paid_fallback_enabled?
      return "is not available for imported homes" if agent.imported_home?

      policy = agent.fallback_policy
      return "needs the owner to turn on paid models for conversations" unless policy&.paid_selection_enabled?
      return "needs a spending cap on the paid fallback settings" unless policy.cap_usd
      return "needs this account's own #{policy.payer_name} key" unless policy.payer_key
      if model_id
        base = base_id(model_id)
        return "is not on #{agent.name}'s list of paid models" unless agent.paid_model_ids.include?(base)
        return "is no longer a paid model the house can use" unless Models.find(base)
      end

      nil
    end

    def available?(agent) = problem(agent).nil?

    # The seat's own lane: one Chaos session per conversation and paid
    # model, separate from the subscription lane and from the fallback's.
    def session_id(agent, chat, model_id)
      "#{agent.uuid}-#{chat.id}#{LANE_INFIX}#{base_id(model_id).parameterize}"
    end

    def lane_session?(session_id) = session_id.to_s.include?(LANE_INFIX)

    # Whether a run was started by a person in a conversation. A person's
    # tag of the resident counts (its provenance is human); a resident's
    # handoff, a rhythm, a commitment or a wake of unknown origin doesn't.
    def human_initiated?(interaction)
      return false unless interaction&.trigger_kind == "conversation" && interaction.chat

      kinds = Array(interaction.wake_source_kinds).map(&:to_s)
      return false if kinds.empty? || !(kinds - HUMAN_WAKE_SOURCES).empty?
      return false if interaction.message_dispatch&.rhythm?
      return false if Commitment.exists?(wake_interaction_id: interaction.id)

      true
    end

  end
end
