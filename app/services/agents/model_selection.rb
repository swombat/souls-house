# The one place that decides which model a resident runs on for a trigger.
# Resolve it once, when execution starts, and use the result for everything that
# turn touches: the model sent to Chaos, the facts the resident is told, the
# interaction record and the reply's attribution. Changes made while a turn
# runs apply to the next turn, never to this one or its retries.
#
# A conversation seat may select a model from the resident's allowlist. With no
# selection, or outside a conversation, the resident's default applies. A
# selection that has stopped being valid is reported as a problem, never
# quietly replaced with the default: the person chose that model.
module Agents
  class ModelSelection

    attr_reader :agent, :chat, :model_id, :provider, :model, :reasoning_effort, :problem, :selected_by_conversation

    # This conversation's own effort, chosen here by a person or the resident
    # or given by the room it started in (RoomModelDefault), or nil when it runs at the resident's usual effort for the model. One the model
    # has since stopped offering is not used.
    attr_reader :seat_effort

    # seats: the conversation's seats by resident id, when the caller has
    # already read them for a list of residents. Without it the seat is read
    # here, which is what a turn wants: the seat as it is now.
    def self.for(agent, chat: nil, seats: nil)
      new(agent, chat: chat, seats: seats)
    end

    def initialize(agent, chat: nil, seats: nil)
      @agent = agent
      @chat = chat
      @seat = seats[agent.id] if seats
      selected = seat&.model_id.presence
      @selected_by_conversation = selected.present? && selected != agent.model_id
      @model_id = selected || agent.model_id
      chosen = seat&.reasoning_effort.presence
      @seat_effort = chosen if chosen && Agent.effort_problem(@model_id, chosen).nil?
      @problem = agent.model_selection_problem(@model_id, paid: true) if @selected_by_conversation
      resolve! unless @problem
    end

    def ok? = problem.nil?

    # A paid model selected for this seat (jNyPne): it runs through the
    # house gateway on the account's own OpenRouter key, on its own lane.
    def paid? = ResidentFallback::Selection.paid_model?(model_id)

    # The selection's problem is that the conversation pinned a model the
    # resident's list no longer carries (#1118). Read from the list itself,
    # not from the problem's wording.
    def off_list?
      return selected_by_conversation && !agent.paid_model_ids.include?(ResidentFallback::Selection.base_id(model_id)) if paid?

      selected_by_conversation && !agent.switchable_model_ids.include?(model_id.to_s)
    end

    def label = Agent.label_for_model(model_id)

    def default_model_id = agent.model_id

    def default_label = agent.model_label

    def seat
      return @seat if defined?(@seat)

      @seat = chat && ChatAgent.find_by(chat_id: chat.id, agent_id: agent.id)
    end

    # What the resident is told at the top of a conversation trigger, so it
    # never has to infer its own model.
    def prompt_section
      return unless agent.model_switching_available? || selected_by_conversation || seat_effort

      lines = [ "## Your model in this conversation", "" ]
      lines << "You are running on #{label} (`#{model}`) for this turn#{effort_clause}."
      lines << if selected_by_conversation
        "This conversation selected it; your default model is #{default_label}."
      elsif seat_effort
        "This is your default model."
      else
        "This is your default model; this conversation has not selected another."
      end
      lines << "That effort is set for this conversation; your usual effort on #{label} is #{usual_effort_label}." if seat_effort
      lines << "Models this conversation can select for you: #{agent.model_choices.map { |choice| choice[:label] }.join(', ')}."
      lines << switch_instructions
      lines << "A model change keeps your Chaos session: what came before is still in your context, written by whichever model was running then."
      lines.compact.join("\n")
    end

    def as_json(*)
      {
        model_id: model_id,
        label: label,
        default_model_id: default_model_id,
        default_label: default_label,
        selected_by_conversation: selected_by_conversation,
        # nil follows the default, whatever it becomes; a model id pins one.
        seat_model_id: seat&.model_id,
        reasoning_effort: reasoning_effort,
        # nil runs at the usual effort; a value is this conversation's own.
        seat_effort: seat_effort,
        usual_effort: agent.usual_effort_for(model_id),
        effort_options: Chat.reasoning_effort_config(base_model_id),
        problem: problem && "#{label} #{problem}",
        paid: paid?,
        choices: choices_with_efforts
      }
    end

    private

    def choices_with_efforts
      agent.model_choices(paid: true).map do |choice|
        choice.merge(efforts: Chat.reasoning_effort_values(ResidentFallback::Selection.base_id(choice[:model_id])))
      end
    end

    def resolve!
      return resolve_paid! if paid?

      selection = Agents::Sandbox.chaos_selection_for(agent, model_id: model_id)
      @provider = selection.fetch(:provider)
      @model = selection.fetch(:model)
      @reasoning_effort = resolved_effort
      if selected_by_conversation && @provider != Agents::Sandbox.chaos_provider_for(agent)
        @problem = "would run through a different provider connection than #{default_label}"
      end
    rescue KeyError, ArgumentError => e
      raise unless selected_by_conversation

      @problem = "cannot be reached with this account's connections (#{e.message})"
    end

    def resolve_paid!
      @provider = "house"
      @model = model_id
      @reasoning_effort = seat_effort || agent.usual_effort_for(model_id)
    end

    def base_model_id = ResidentFallback::Selection.base_id(model_id)

    # This conversation's effort, then the resident's own for the model (its
    # default model's effort, or the one set beside an alternative), then the
    # model's profile default (Agent#usual_effort_for). An effort never moves
    # between models (pJWRRj): low on Sol is not carried over to Astra.
    def resolved_effort
      effort = seat_effort || agent.usual_effort_for(model_id)
      if model_id.to_s.start_with?("kimi-code/")
        config = Chat.reasoning_effort_config(model_id)
        effort = config[:default].to_s if effort.blank? || effort == "default"
        unless config[:options].any? { |option| option[:value] == effort }
          raise ArgumentError, "Kimi Code requires one of #{config[:options].map { |option| option[:value] }.join(', ')}"
        end
      end
      effort
    end

    def usual_effort_label
      usual = agent.usual_effort_for(model_id)
      return usual unless usual.blank? || usual == "default"

      "the provider's default (#{Chat.reasoning_effort_config(base_model_id)[:default]})"
    end

    def effort_clause
      return "" if reasoning_effort.blank? || reasoning_effort == "default"

      ", reasoning effort #{reasoning_effort}"
    end

    def switch_instructions
      return unless chat

      if agent.resident_may_switch_model?
        "You may change it yourself: `soulshouse-model #{chat.to_param} <model_id> [effort]` (or `default`). It applies from your next turn in this conversation and does not start one."
      else
        "People in the conversation can change it from your button in the room; you cannot change it yourself."
      end
    end

  end
end
