# A conversation or rhythm pinned to a model that has since left the
# resident's list moves forward to that model's successor, when the list
# carries one (Daniel, ewWyMe, 26 Nov: "if a resident in a thread is set to
# say Sol 6.1, but they don't have access to Sol 6.1 anymore, but they have
# access to Sol 6.2, it should automatically fail forwards").
#
# The rules, from the build thread (JlRlKe) with Mira's review:
# - Lineage is written down here, never guessed at dispatch.
# - A model with no entry, or a line whose newer models are all off the list,
#   falls back to the resident's default (the seat is cleared, so it follows
#   the default) with a house line saying so. Until 18 Dec this refused the
#   turn instead (#1118); a one-resident room an app posted into then failed
#   every message in 0.2 s for a day with only a system notice nobody read
#   (Miriam, JdWDoj; Daniel in YmKggj: "do it"). A paid pin never falls back:
#   it is a person's choice of a billed model, refused visibly as before.
# - Forward only, within one line, and only to a model the resident may
#   select (its default counts).
# - Only the pin that has stopped working moves: this conversation's seat,
#   and the rhythm seat that seeds it. A room's model default is shared by
#   everyone who joins that room and is never rewritten here; the seat it
#   seeded is the resident's own and moves like any other.
# - Each write is conditional on the row still holding the model that was
#   read, so a person's re-pick made meanwhile wins, and two wakes racing
#   produce one move and one house line.
# - Anything other than "not on the list" (a provider connection, an
#   outage, a rate limit) never moves a pin.
module Agents
  class ModelSuccession

    # model id => the model that replaced it in the same line. Add the
    # predecessor's entry in the PR that adds a model to
    # Chat::ModelSelection::MODELS. Entries may name ids that have left the
    # catalogue, so old pins still resolve.
    SUCCESSORS = {
      # Anthropic
      "anthropic/claude-opus-4.1" => "anthropic/claude-opus-4.5",
      "anthropic/claude-opus-4.5" => "anthropic/claude-opus-4.6",
      "anthropic/claude-opus-4.6" => "anthropic/claude-opus-4.7",
      "anthropic/claude-opus-4.7" => "anthropic/claude-opus-4.8",
      "anthropic/claude-opus-4.8" => "anthropic/claude-opus-5",
      "anthropic/claude-opus-5" => "anthropic/claude-opus-5.5",
      "anthropic/claude-fable-5" => "anthropic/claude-fable-5.1",
      "anthropic/claude-fable-5.1" => "anthropic/claude-fable-5.2",
      "anthropic/claude-sonnet-4.5" => "anthropic/claude-sonnet-4.6",
      "anthropic/claude-sonnet-4.6" => "anthropic/claude-sonnet-5",
      "anthropic/claude-haiku-4.5" => "anthropic/claude-haiku-5.5",
      # OpenAI: GPT-6 lines by name; the unnamed GPT-5 line stops at 5.5,
      # since 5.6 split into Sol, Terra and Luna and none is its single heir.
      "openai/gpt-5.6-sol" => "openai/gpt-6-sol",
      "openai/gpt-6-sol" => "openai/gpt-6.1-sol",
      "openai/gpt-6.1-sol" => "openai/gpt-6.2-sol",
      "openai/gpt-6-astra" => "openai/gpt-6.2-astra",
      "openai/gpt-6.2-astra" => "openai/gpt-6.3-astra",
      "openai/gpt-5.6-terra" => "openai/gpt-6.1-terra",
      "openai/gpt-5.6-luna" => "openai/gpt-6-luna",
      "openai/gpt-5" => "openai/gpt-5.1",
      "openai/gpt-5.1" => "openai/gpt-5.2",
      "openai/gpt-5.2" => "openai/gpt-5.4",
      "openai/gpt-5.4" => "openai/gpt-5.5",
      "openai/gpt-5-mini" => "openai/gpt-5.4-mini",
      "openai/gpt-5-nano" => "openai/gpt-5.4-nano",
      # Google. Gemini 4's codenames (Argon, Carbon, Hydrogen, Neon) have no
      # recorded order yet, so pins on them block rather than guess.
      "google/gemini-2.5-pro" => "google/gemini-3.1-pro-preview",
      "google/gemini-2.5-flash" => "google/gemini-3-flash-preview",
      "google/gemini-3-flash-preview" => "google/gemini-3.5-flash",
      "google/gemini-3.5-flash" => "google/gemini-3.6-flash",
      "google/gemini-3.6-flash" => "google/gemini-3.7-flash",
      "google/gemini-3.7-flash" => "google/gemini-3.8-flash",
      "google/gemini-2.5-flash-lite" => "google/gemini-3.1-flash-lite",
      "google/gemini-3.1-flash-lite" => "google/gemini-3.5-flash-lite",
      # xAI
      "x-ai/grok-4.3" => "x-ai/grok-4.5",
      "x-ai/grok-4.5" => "x-ai/grok-4.6",
      "x-ai/grok-4.6" => "x-ai/grok-4.7"
    }.freeze

    Move = Data.define(:from_model_id, :to_model_id, :rhythm)

    # The nearest newer model in model_id's line that the resident may
    # select (6.1 Sol skips a delisted 6.2 Sol for 6.3 Sol), or nil. Pure:
    # reads, never writes.
    def self.successor_for(agent, model_id)
      seen = Set[model_id.to_s]
      current = model_id.to_s
      while (following = SUCCESSORS[current]) && seen.add?(following)
        return following if Agent.model_family(following) == Agent.model_family(model_id) &&
          agent.model_selection_problem(following).nil?

        current = following
      end
      nil
    end

    # The model a pin will actually run on: the pin itself while the resident
    # may use it, otherwise the successor the next turn will move it to, or
    # the pin unchanged when there is none (and the turn will be refused).
    # Read-only, for the gates that run before the turn does (the allowance
    # brake at rhythm preflight, admission and dispatch reservation), so a
    # low reading on a retired model can't skip a run its successor has room
    # for, and a braked successor can't be bypassed through the old pin.
    def self.effective_model_id(agent, model_id)
      return model_id if model_id.blank? || model_id.to_s == agent.model_id.to_s
      return model_id if agent.switchable_model_ids.include?(model_id.to_s)

      successor_for(agent, model_id) || (falls_back?(model_id) ? agent.model_id : model_id)
    end

    # A pin that has left the resident's list and that nothing will move: only
    # a paid pin now (every other one moves forward or falls back to the
    # default). Its turn is refused before any provider is called, so the
    # gates before the turn must let it through to that refusal (and its
    # owner notice) rather than measure a model that will never run (Mira,
    # JlRlKe).
    def self.unresolvable?(agent, model_id)
      return false if model_id.blank? || model_id.to_s == agent.model_id.to_s
      return false if agent.switchable_model_ids.include?(model_id.to_s)

      successor_for(agent, model_id).nil? && !falls_back?(model_id)
    end

    # With no successor, any pin but a paid one falls back to the default.
    def self.falls_back?(model_id)
      !ResidentFallback::Selection.paid_model?(model_id)
    end

    # Call when a turn starts, before its model is resolved. Returns the Move
    # it committed, or nil when nothing moved.
    def self.repair!(agent, chat:)
      new(agent, chat).repair!
    end

    def initialize(agent, chat)
      @agent = agent
      @chat = chat
    end

    def repair!
      return unless @chat&.persisted?

      seat = ChatAgent.find_by(chat_id: @chat.id, agent_id: @agent.id)
      pinned = seat&.model_id.presence
      return unless pinned && off_list?(pinned)

      successor = self.class.successor_for(@agent, pinned)
      return unless successor || self.class.falls_back?(pinned)

      # nil: the seat follows the resident's default, as "Use resident
      # default" leaves it, so a later change of default is followed too.
      ChatAgent.transaction do
        moved = ChatAgent.where(id: seat.id, model_id: pinned)
          .update_all(model_id: successor, reasoning_effort: effort_on(successor, seat.reasoning_effort))
        next unless moved == 1

        rhythm = repair_rhythm_seat(pinned, successor)
        if successor
          ConversationModelEvent.moved_forward!(seat: seat.reload, from_model_id: pinned, to_model_id: successor, rhythm: rhythm)
        else
          ConversationModelEvent.fell_back_to_default!(seat: seat.reload, from_model_id: pinned, rhythm: rhythm)
        end
        Move.new(from_model_id: pinned, to_model_id: successor || @agent.model_id, rhythm: rhythm)
      end
    end

    private

    # The conversation's own effort goes with the pin to a successor that
    # offers it. On the default model it would be someone's choice for another
    # model, so it is dropped.
    def effort_on(successor, effort)
      effort if successor && effort && Agent.effort_problem(successor, effort).nil?
    end

    def off_list?(model_id)
      model_id != @agent.model_id && !@agent.switchable_model_ids.include?(model_id)
    end

    # A rhythm's own seat is the authority its next occurrence copies from
    # (Rhythm#apply_seat_models); moving only this conversation's copy would
    # break again at the next dispatch. Returns the rhythm when it moved.
    def repair_rhythm_seat(pinned, successor)
      rhythm_id = RhythmOccurrence.where(chat_id: @chat.id).pick(:rhythm_id)
      return unless rhythm_id

      moved = RhythmAgent.where(rhythm_id: rhythm_id, agent_id: @agent.id, model_id: pinned)
        .update_all(model_id: successor, updated_at: Time.current)
      Rhythm.find_by(id: rhythm_id) if moved == 1
    end

  end
end
