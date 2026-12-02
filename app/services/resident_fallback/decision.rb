# Whether a resident may answer on its paid fallback (#690), and the one
# place a paid call is admitted. Admission is per provider call, not per turn:
# a Chaos turn is many calls, and only a call whose worst case fits inside
# what is left of the owner's cap is sent. A turn can therefore stop part way
# when its next call doesn't fit; it never runs past the cap.
#
# Refusal codes become the run's failure category (FailureReport), so the
# owner and the room read why. `fallback_off` refuses nothing: a resident
# whose owner hasn't opted in behaves exactly as before.
module ResidentFallback
  class Decision

    REFUSALS = %w[fallback_payer_key_missing fallback_cap_reached fallback_model_unavailable].freeze
    PURPOSES = %w[fallback selection].freeze

    class Refused < StandardError

      attr_reader :code

      def initialize(code, message)
        @code = code
        super(message)
      end

    end

    attr_reader :agent, :policy, :code

    def self.for(agent, at: Time.current)
      new(agent, at: at)
    end

    def initialize(agent, at: Time.current)
      @agent = agent
      @at = at
      @policy = agent.fallback_policy
      @code = decide
    end

    def ok? = code.nil?

    def off? = code == "fallback_off"

    def refused? = REFUSALS.include?(code)

    def reason
      self.class.reason_for(code, agent: agent, policy: policy, at: @at)
    end

    def self.reason_for(code, agent:, policy:, at: Time.current, purpose: "fallback")
      case code
      when "fallback_payer_key_missing"
        "#{agent.name}'s paid fallback is on, but this account has no #{policy.payer_name} key of its own, so it can't run."
      when "fallback_cap_reached"
        spender = purpose == "selection" ? "paid OpenRouter spending (paid models and fallback share one cap)" : "paid fallback"
        "#{agent.name}'s #{spender} has reached its cap of $#{format('%.2f', policy.cap_usd)} this #{policy.cap_period}. " \
          "It can run again from #{policy.period_end(at).utc.to_date.to_fs(:long)} (UTC)."
      when "fallback_model_unavailable"
        "#{agent.name}'s paid fallback model is no longer one the fallback can use."
      end
    end

    # Admit one paid call: under the policy's row lock, refuse unless its
    # worst case fits in what is left of the cap, then hold that worst case
    # as a pending call. Concurrent calls from every conversation queue on
    # the same lock and see each other's reservations, whatever they are for:
    # the automatic fallback and a conversation's selected paid model
    # (purpose "selection", jNyPne) spend from the one cap.
    #
    # model_id: the model the caller built its request for. For the fallback
    # it is checked against the policy under the lock, so a request built
    # before the owner changed the model is never priced at (or counted
    # against) the new one. For a selection it is the paid model itself, and
    # the owner's paid-selection opt-in is read again under the lock: turned
    # off between two calls of one turn, the next call is refused. The
    # fallback's own switch (`enabled`) is never consulted for a selection,
    # and the selection's never for the fallback.
    def self.admit_call!(agent, input_bound_tokens:, max_output_tokens:, turn: nil, model_id: nil, purpose: "fallback",
      interaction: nil, at: Time.current)
      raise ArgumentError, "unknown purpose #{purpose}" unless PURPOSES.include?(purpose)
      selection = purpose == "selection"
      raise ArgumentError, "a selection names its model" if selection && model_id.blank?

      policy = agent.fallback_policy
      unless policy
        raise Refused.new(*selection_refusal(agent)) if selection

        raise Refused.new("fallback_off", "Paid fallback is off.")
      end
      policy.with_lock do
        if selection
          agent.reload
          if (problem = Selection.problem(agent, Selection.model_id_for(model_id)))
            raise Refused.new("paid_selection_unavailable", "#{Selection.label(model_id)} #{problem}.")
          end
          committed = policy.committed_usd(at)
          unless committed.finite? && committed < policy.cap_usd
            raise Refused.new("fallback_cap_reached", reason_for("fallback_cap_reached", agent: agent, policy: policy, at: at, purpose: purpose))
          end
        else
          code = new(agent, at: at).code
          raise Refused.new(code, reason_for(code, agent: agent, policy: policy, at: at)) if code
          if model_id && policy.model_id != model_id
            raise Refused.new("fallback_model_unavailable", "#{agent.name}'s paid fallback model changed while this call was being prepared.")
          end
        end

        priced_model_id = selection ? model_id : policy.model_id
        config = Models.find(priced_model_id)
        max_output = [ max_output_tokens.to_i, config.fetch(:max_output_tokens) ].min
        reservation = Models.reservation_usd(priced_model_id, input_bound_tokens: input_bound_tokens, max_output_tokens: max_output)
        # Written as "admit only if it provably fits": a non-finite total
        # (which no row should hold) refuses instead of comparing false.
        total = policy.committed_usd(at) + reservation
        unless total.finite? && total <= policy.cap_usd
          raise Refused.new("fallback_cap_reached", reason_for("fallback_cap_reached", agent: agent, policy: policy, at: at, purpose: purpose))
        end

        ResidentFallbackCall.create!(
          agent: agent, resident_fallback_turn: turn, admitted_at: at, purpose: purpose, agent_runtime_interaction: interaction,
          upstream_model: config.fetch(:upstream_model), max_price: config.fetch(:max_price),
          input_bound_tokens: input_bound_tokens, max_output_tokens: max_output, reservation_usd: reservation
        )
      end
    end

    def self.selection_refusal(agent)
      [ "paid_selection_unavailable", "#{agent.name}'s paid models #{Selection.problem(agent) || 'are not set up'}." ]
    end

    private

    def decide
      return "fallback_off" unless policy&.enabled?
      return "fallback_model_unavailable" unless policy.model_config
      return "fallback_payer_key_missing" unless policy.payer_key
      committed = policy.committed_usd(@at)
      return "fallback_cap_reached" unless committed.finite? && committed < policy.cap_usd

      nil
    end

  end
end
