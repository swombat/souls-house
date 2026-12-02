# The call boundary for a conversation's selected paid model (jNyPne):
# `paid/<model>` is served only for a call made by this resident's own
# unfinished run that was dispatched on that very model, started by a person
# in a conversation. Each call is admitted under the fallback policy's lock
# (Decision.admit_call!, purpose "selection"), where the owner's paid-selection
# opt-in, the model, the payer key and the shared cap are all read again, so
# a switch turned off between two calls of a turn stops the next one. The
# ledger row names the run, and records which provider answered.
#
# Everything else about the call (bounded input, text and function tools
# only, pinned vendor, max_price, no provider fallbacks) is HouseInference's,
# and settlement is the fallback's (ResidentFallback::Gateway::LedgerCall).
module ResidentFallback
  class SelectionGateway < HouseInference::Gateway

    def initialize(agent:, input:, run_id:)
      super(agent: agent, input: input)
      @run_id = run_id.to_s
    end

    def call(&block)
      super do |chunk|
        note_provider(chunk)
        block&.call(chunk)
      end.tap { |result| note_provider_from(result) }
    ensure
      record_provider!
    end

    private

    def authorize!
      @model_id = @input["model"].to_s
      refuse!("paid_selection_unavailable", "This is not a paid model.") unless Selection.paid_model?(@model_id)
      @run = open_run
      refuse!("paid_selection_unavailable", "A paid model answers only a person's turn in the conversation that chose it.") unless @run
      if (problem = Selection.problem(@agent, @model_id))
        refuse!("paid_selection_unavailable", "#{Selection.label(@model_id)} #{problem}.")
      end
      Models.offering(Selection.base_id(@model_id)) or refuse!("paid_selection_unavailable", "This paid model is not available.")
    end

    # The run this call belongs to: this resident's, still running, a
    # person's conversation turn, dispatched on this paid model on its lane.
    def open_run
      return unless @run_id.match?(/\A\d{1,18}\z/)

      run = @agent.agent_runtime_interactions.find_by(id: @run_id, finished_at: nil, provider: "house", model: @model_id)
      return unless run && Selection.lane_session?(run.session_id) && Selection.human_initiated?(run)

      run
    end

    def upstream_key
      @agent.fallback_policy&.payer_key or refuse!("paid_selection_unavailable", "This account has no OpenRouter key of its own.")
    end

    def reserve!(_offering, body)
      call = Decision.admit_call!(@agent, input_bound_tokens: HouseInference::Request.input_bound(@input),
        max_output_tokens: body.fetch("max_tokens"), model_id: Selection.base_id(@model_id), purpose: "selection",
        interaction: @run)
      @ledger_call = Gateway::LedgerCall.new(call, sent: -> { sent? })
    rescue Decision::Refused => e
      refuse!(e.code, e.message)
    end

    def provider_refused(reason)
      HouseInference::Error.new("The paid model's provider could not complete this request.",
        code: "fallback_provider_refused", status: 502, reason: reason)
    end

    def refuse!(code, message)
      raise HouseInference::Error.new(message, code: code, status: code == "fallback_cap_reached" ? 402 : 403)
    end

    # OpenRouter names the provider that served the call on each stream
    # event and on a completion; kept on the ledger row so a run's calls can
    # be checked against the pinned route.
    def note_provider(chunk)
      return if @upstream_provider

      chunk.to_s.scan(/"provider"\s*:\s*"([^"]{1,80})"/) { |match| @upstream_provider ||= match.first }
    end

    def note_provider_from(result)
      @upstream_provider ||= result["provider"].to_s.first(80).presence if result.is_a?(Hash)
    end

    def record_provider!
      return unless @ledger_call && @upstream_provider

      @ledger_call.call.update_columns(upstream_provider: @upstream_provider)
    rescue StandardError => e
      Rails.logger.warn("[ResidentFallback::SelectionGateway] provider not recorded (#{e.class.name})")
    end

  end
end
