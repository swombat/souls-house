require "test_helper"

class Agents::ModelSuccessionTest < ActiveSupport::TestCase

  setup do
    @agent = agents(:research_assistant)
    @agent.update!(model_id: "anthropic/claude-opus-5.5", switchable_model_ids: [ "anthropic/claude-fable-5.2" ])
    @chat = conversation
  end

  def conversation
    chat = @agent.account.chats.new(model_id: "openrouter/auto", manual_responses: true)
    chat.agent_ids = [ @agent.id ]
    chat.save!
    chat
  end

  def seat(chat = @chat) = ChatAgent.find_by!(chat: chat, agent: @agent)

  # A pin that has left the list can't be made through select_model!, which
  # refuses it; it is what a list edit leaves behind.
  def pin!(model_id, chat = @chat) = seat(chat).update_column(:model_id, model_id)

  def house_lines(chat = @chat) = chat.messages.where(role: "system").pluck(:content)

  test "successor_for walks the line forward to the first model the resident may select" do
    assert_equal "anthropic/claude-fable-5.2", Agents::ModelSuccession.successor_for(@agent, "anthropic/claude-fable-5")
    assert_equal "anthropic/claude-opus-5.5", Agents::ModelSuccession.successor_for(@agent, "anthropic/claude-opus-4.8"),
      "the resident's default counts as a model it may select"
    assert_nil Agents::ModelSuccession.successor_for(@agent, "anthropic/claude-sonnet-4.6"), "no newer Sonnet on the list"
    assert_nil Agents::ModelSuccession.successor_for(@agent, "google/gemini-4-carbon"), "unrecorded lineage never guesses"
  end

  test "GPT-6 Astra pins walk forward through 6.2 to 6.3 Astra" do
    @agent.update!(model_id: "openai/gpt-6.3-astra", switchable_model_ids: [])
    assert_equal "openai/gpt-6.3-astra", Agents::ModelSuccession.successor_for(@agent, "openai/gpt-6.2-astra")
    assert_equal "openai/gpt-6.3-astra", Agents::ModelSuccession.successor_for(@agent, "openai/gpt-6-astra")
  end

  test "a conversation pin off the list moves to its successor, once, with one house line" do
    pin!("anthropic/claude-fable-5.1")
    assert_not Agents::ModelSelection.for(@agent, chat: @chat).ok?

    move = Agents::ModelSuccession.repair!(@agent, chat: @chat)

    assert_equal "anthropic/claude-fable-5.2", move.to_model_id
    assert_equal "anthropic/claude-fable-5.2", seat.model_id
    selection = Agents::ModelSelection.for(@agent, chat: @chat)
    assert selection.ok?
    assert_equal "anthropic/claude-fable-5.2", selection.model_id
    assert_equal 1, house_lines.size
    assert_match(/moved from Claude Fable 5\.1 to Claude Fable 5\.2, because Claude Fable 5\.1 is no longer on/, house_lines.first)

    assert_nil Agents::ModelSuccession.repair!(@agent, chat: @chat), "a second wake finds nothing to move"
    assert_equal 1, house_lines.size
  end

  test "the conversation's effort goes to a successor that offers it, and is dropped otherwise" do
    { "max" => "max", "ultra" => nil }.each do |chosen, kept|
      chat = conversation
      seat(chat).update_columns(model_id: "anthropic/claude-fable-5", reasoning_effort: chosen)
      Agents::ModelSuccession.repair!(@agent, chat: chat)
      assert_equal "anthropic/claude-fable-5.2", seat(chat).model_id
      assert_equal kept.inspect, seat(chat).reasoning_effort.inspect
    end

    @agent.update!(switchable_model_ids: [])
    seat.update_columns(model_id: "anthropic/claude-sonnet-5", reasoning_effort: "max")
    Agents::ModelSuccession.repair!(@agent, chat: @chat)
    assert_nil seat.model_id
    assert_nil seat.reasoning_effort, "a choice made for another model never lands on the default"
  end

  test "no successor on the list falls back to the default, once, with one house line" do
    @agent.update!(switchable_model_ids: [])
    pin!("anthropic/claude-sonnet-5")
    assert_not Agents::ModelSelection.for(@agent, chat: @chat).ok?
    assert_equal "anthropic/claude-opus-5.5", Agents::ModelSuccession.effective_model_id(@agent, "anthropic/claude-sonnet-5")
    assert_not Agents::ModelSuccession.unresolvable?(@agent, "anthropic/claude-sonnet-5")

    move = Agents::ModelSuccession.repair!(@agent, chat: @chat)

    assert_equal "anthropic/claude-opus-5.5", move.to_model_id
    assert_nil seat.model_id, "the seat follows the default, as \"Use resident default\" leaves it"
    selection = Agents::ModelSelection.for(@agent, chat: @chat)
    assert selection.ok?
    assert_equal "anthropic/claude-opus-5.5", selection.model_id
    assert_equal 1, house_lines.size
    assert_match(/is now its default, Claude Opus 5\.5, because Claude Sonnet 5 is no longer on .*nothing newer in its line is/, house_lines.first)

    assert_nil Agents::ModelSuccession.repair!(@agent, chat: @chat), "a second wake finds nothing to move"
    assert_equal 1, house_lines.size
  end

  test "a paid pin off the list never falls back: it stays refused" do
    @agent.update!(switchable_model_ids: [])
    paid = "#{ResidentFallback::Selection::PREFIX}anthropic/claude-sonnet-5"
    pin!(paid)

    assert_nil Agents::ModelSuccession.repair!(@agent, chat: @chat)
    assert_equal paid, seat.model_id
    assert Agents::ModelSuccession.unresolvable?(@agent, paid)
    assert_empty house_lines
  end

  test "a pin that is still on the list, or the default, is never touched" do
    pin!("anthropic/claude-fable-5.2")
    assert_nil Agents::ModelSuccession.repair!(@agent, chat: @chat)
    pin!(nil)
    assert_nil Agents::ModelSuccession.repair!(@agent, chat: @chat)
    assert_empty house_lines
  end

  test "a person's re-pick made after the pin was read wins" do
    pin!("anthropic/claude-fable-5.1")
    stale = seat
    ChatAgent.stub(:find_by, stale) do
      # The person picks the default between the read and the write.
      ChatAgent.where(id: stale.id).update_all(model_id: nil)
      assert_nil Agents::ModelSuccession.repair!(@agent, chat: @chat)
    end
    assert_nil seat.model_id
    assert_empty house_lines
  end

  # RoomModelDefault is per resident and room. Mira's review: cover a stale
  # row for the resident who loses access, for seats it already seeded and
  # for seats it seeds afterwards.
  test "a stale room default: its seeded seat moves, new seats start on the successor, the row stays as set" do
    room = Room.create!(account: @agent.account, name: "Succession room")
    @agent.update!(switchable_model_ids: [ "anthropic/claude-fable-5.1", "anthropic/claude-fable-5.2" ])
    RoomModelDefault.set!(account: @agent.account, room: room, agent: @agent, model_id: "anthropic/claude-fable-5.1")
    seeded = in_room(room)
    assert_equal "anthropic/claude-fable-5.1", seat(seeded).model_id
    @agent.update!(switchable_model_ids: [ "anthropic/claude-fable-5.2" ])

    Agents::ModelSuccession.repair!(@agent, chat: seeded)
    assert_equal "anthropic/claude-fable-5.2", seat(seeded).model_id, "the seat it seeded moves at its next turn"
    assert_equal "anthropic/claude-fable-5.2", seat(in_room(room)).model_id, "a new seat starts on the successor"
    assert_equal "anthropic/claude-fable-5.1", RoomModelDefault.find_by!(room: room, agent: @agent).model_id,
      "the row is whoever set it's to change; the Rooms page reports it"

    @agent.update!(switchable_model_ids: [])
    assert_nil seat(in_room(room)).model_id, "with no successor a new seat follows the resident's default, as before"
  end

  # The case that started it: Alanis's rhythms were pinned to GPT-6.1 Sol,
  # which left her list while GPT-6.2 Sol was on it.
  test "a rhythm pin moves at its first run and the rhythm itself carries the new model" do
    @agent.update!(model_id: "openai/gpt-6.2-astra", switchable_model_ids: [ "openai/gpt-6.2-sol" ])
    rhythms = Array.new(4) do |index|
      rhythm = Rhythm.create!(account: @agent.account, creator: users(:user_1), title: "Rhythm #{index}",
        opening: "Keep going.", agents: [ @agent ], cadence: "daily", time_of_day: "09:00", timezone: "UTC",
        next_run_at: 1.day.ago)
      rhythm.rhythm_agents.update_all(model_id: "openai/gpt-6.1-sol")
      rhythm
    end

    occurrence = rhythms.first.fire!(manual: true, request_key: SecureRandom.hex(8), requested_by_user: users(:user_1)).occurrence
    chat = occurrence.chat
    assert_equal "openai/gpt-6.1-sol", seat(chat).model_id, "the dispatch copied the stale pin"

    move = Agents::ModelSuccession.repair!(@agent, chat: chat)

    assert_equal rhythms.first, move.rhythm
    assert_equal "openai/gpt-6.2-sol", seat(chat).model_id
    assert_equal "openai/gpt-6.2-sol", rhythms.first.rhythm_agents.sole.model_id
    assert_match(/The rhythm "Rhythm 0" will use GPT-6\.2 Sol from now on too/, house_lines(chat).last)
    assert_equal [ "openai/gpt-6.1-sol" ] * 3, rhythms.drop(1).map { |rhythm| rhythm.rhythm_agents.sole.model_id },
      "each rhythm moves at its own run, in its own thread"
    assert_equal "openai/gpt-6.2-sol", rhythms.first.fire!(manual: true, request_key: SecureRandom.hex(8), requested_by_user: users(:user_1)).occurrence.chat.chat_agents.sole.model_id
  end

  # Reed's review of #1394: the rhythm branch of the fallback, end to end.
  test "a rhythm pin with no successor falls back: the rhythm follows the default too" do
    @agent.update!(switchable_model_ids: [])
    rhythm = Rhythm.create!(account: @agent.account, creator: users(:user_1), title: "Fallback rhythm",
      opening: "Keep going.", agents: [ @agent ], cadence: "daily", time_of_day: "09:00", timezone: "UTC",
      next_run_at: 1.day.ago)
    rhythm.rhythm_agents.update_all(model_id: "anthropic/claude-sonnet-5")

    chat = rhythm.fire!(manual: true, request_key: SecureRandom.hex(8), requested_by_user: users(:user_1)).occurrence.chat
    assert_equal "anthropic/claude-sonnet-5", seat(chat).model_id, "the dispatch copied the stale pin"

    move = Agents::ModelSuccession.repair!(@agent, chat: chat)

    assert_equal rhythm, move.rhythm
    assert_nil seat(chat).model_id
    assert_nil rhythm.rhythm_agents.sole.model_id, "the rhythm itself now follows the default"
    assert_match(/The rhythm "Fallback rhythm" will use the default from now on too/, house_lines(chat).last)
    assert_nil rhythm.fire!(manual: true, request_key: SecureRandom.hex(8), requested_by_user: users(:user_1)).occurrence.chat.chat_agents.sole.model_id,
      "the next occurrence starts on the default"
  end

  test "a provider problem is not a reason to move" do
    @agent.update!(switchable_model_ids: [ "anthropic/claude-fable-5.1", "anthropic/claude-fable-5.2" ])
    pin!("anthropic/claude-fable-5.1")
    assert_nil Agents::ModelSuccession.repair!(@agent, chat: @chat)
    assert_equal "anthropic/claude-fable-5.1", seat.model_id
  end

  test "every recorded successor stays inside its provider family" do
    Agents::ModelSuccession::SUCCESSORS.each do |from, to|
      assert_equal Agent.model_family(from), Agent.model_family(to), "#{from} => #{to}"
    end
  end

  private

  def in_room(room)
    chat = @agent.account.chats.new(model_id: "openrouter/auto", manual_responses: true, room: room)
    chat.agent_ids = [ @agent.id ]
    chat.save!
    chat
  end

end
