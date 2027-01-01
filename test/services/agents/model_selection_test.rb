require "test_helper"

class Agents::ModelSelectionTest < ActiveSupport::TestCase

  setup do
    @agent = agents(:research_assistant)
    @agent.update!(model_id: "anthropic/claude-opus-5.5", reasoning_effort: "high",
      switchable_model_ids: [ "anthropic/claude-fable-5.1" ])
    @room_a = room
    @room_b = room
  end

  def room
    chat = @agent.account.chats.new(model_id: "openrouter/auto", manual_responses: true)
    chat.agent_ids = [ @agent.id ]
    chat.save!
    chat
  end

  def seat(chat) = ChatAgent.find_by!(chat: chat, agent: @agent)

  test "Kimi Code defaults are explicit and disabled thinking is refused" do
    @agent.assign_attributes(model_id: "kimi-code/kimi-for-coding", reasoning_effort: "default")
    selection = Agents::ModelSelection.for(@agent)
    assert_equal "kimi", selection.provider
    assert_equal "kimi-for-coding", selection.model
    assert_equal "max", selection.reasoning_effort
    @agent.reasoning_effort = "none"
    assert_raises(ArgumentError) { Agents::ModelSelection.for(@agent) }
  end

  test "no selection runs the default with the resident's own effort" do
    selection = Agents::ModelSelection.for(@agent, chat: @room_a)

    assert selection.ok?
    assert_equal "anthropic/claude-opus-5.5", selection.model_id
    assert_not selection.selected_by_conversation
    assert_equal "high", selection.reasoning_effort
    assert_equal Agents::Sandbox.chaos_model_for(@agent), selection.model
  end

  test "a selected model runs at its own profile default, not the resident's configured effort" do
    @agent.update!(reasoning_effort: "low")
    seat(@room_a).select_model!("anthropic/claude-fable-5.1", by: users(:user_1))

    assert_equal "low", Agents::ModelSelection.for(@agent, chat: @room_b).reasoning_effort
    selected = Agents::ModelSelection.for(@agent, chat: @room_a)
    assert_equal Chat.reasoning_effort_config("anthropic/claude-fable-5.1")[:default].to_s, selected.reasoning_effort
    assert_not_equal "low", selected.reasoning_effort
    assert_equal selected.reasoning_effort, selected.as_json[:reasoning_effort]
  end

  test "a selected model runs at the effort set for it on the resident, until the conversation chooses one" do
    @agent.update!(reasoning_effort: "low", model_efforts: { "anthropic/claude-fable-5.1" => "max" })
    seat(@room_a).select_model!("anthropic/claude-fable-5.1", by: users(:user_1))
    assert_equal "max", Agents::ModelSelection.for(@agent, chat: @room_a).reasoning_effort
    assert_equal "low", Agents::ModelSelection.for(@agent, chat: @room_b).reasoning_effort

    assert seat(@room_a).select_model!("anthropic/claude-fable-5.1", effort: "medium", by: users(:user_1))
    selection = Agents::ModelSelection.for(@agent, chat: @room_a)
    assert_equal "medium", selection.reasoning_effort
    assert_equal "max", selection.as_json[:usual_effort]
    assert_includes selection.prompt_section, "reasoning effort medium"
    assert_includes selection.prompt_section, "your usual effort on Claude Fable 5.1 is max"
  end

  # Mira's case (JOonaJ): same model, and the chosen effort happens to be one
  # nobody would notice was missing from the notice.
  test "the same model at another effort is a change the notice names, and default undoes it" do
    room_seat = seat(@room_a)
    assert room_seat.select_model!("anthropic/claude-opus-5.5", effort: "medium", by: users(:user_1))
    assert_not room_seat.select_model!("anthropic/claude-opus-5.5", effort: "medium", by: users(:user_1))

    selection = Agents::ModelSelection.for(@agent, chat: @room_a)
    assert_equal "medium", selection.reasoning_effort
    assert_not selection.selected_by_conversation
    assert_includes selection.prompt_section, "That effort is set for this conversation; your usual effort on Claude Opus 5.5 is high."
    assert_includes @room_a.messages.where(role: "system").last.content,
      "will run on Claude Opus 5.5 at medium effort in this conversation from its next turn, " \
      "instead of its default, Claude Opus 5.5 at the usual high effort."

    assert room_seat.select_model!("default", by: users(:user_1))
    assert_equal "high", Agents::ModelSelection.for(@agent, chat: @room_a).reasoning_effort
    assert_nil room_seat.reload.reasoning_effort
    assert_includes @room_a.messages.where(role: "system").last.content, "will run on its default, Claude Opus 5.5 at the usual high effort,"
  end

  # Mira, #1579: chosen high and usual high once read the same, the repeat was
  # refused as a duplicate message, and the reset rolled back.
  test "the usual effort chosen by name and then released is two changes with two lines" do
    room_seat = seat(@room_a)
    room_seat.select_model!("anthropic/claude-opus-5.5", by: users(:user_1))
    assert room_seat.select_model!("anthropic/claude-opus-5.5", effort: "high", by: users(:user_1))
    assert room_seat.select_model!("anthropic/claude-opus-5.5", by: users(:user_1))
    assert room_seat.select_model!("anthropic/claude-opus-5.5", effort: "high", by: users(:user_1))
    assert_equal "high", room_seat.reload.reasoning_effort
  end

  test "an effort with the default model follows the default, and gives way if the new one does not offer it" do
    seat(@room_a).select_model!("default", effort: "max", by: users(:user_1))
    assert_nil seat(@room_a).model_id
    assert_equal "max", Agents::ModelSelection.for(@agent, chat: @room_a).reasoning_effort

    @agent.update!(model_id: "anthropic/claude-fable-5.1", switchable_model_ids: [ "anthropic/claude-opus-5.5" ])
    assert_equal "max", Agents::ModelSelection.for(@agent, chat: @room_a).reasoning_effort
    @agent.update!(model_id: "google/gemini-4-neon", switchable_model_ids: [], reasoning_effort: "medium")
    assert_equal "medium", Agents::ModelSelection.for(@agent, chat: @room_a).reasoning_effort
  end

  test "an effort chosen for the default model shows even when there is nothing to switch to" do
    @agent.update!(switchable_model_ids: [])
    seat(@room_a).select_model!("anthropic/claude-opus-5.5", effort: "low", by: @agent)
    assert_includes Agents::ModelSelection.for(@agent, chat: @room_a).prompt_section, "reasoning effort low"
  end

  test "an effort never follows the conversation to another model" do
    room_seat = seat(@room_a)
    room_seat.select_model!("anthropic/claude-opus-5.5", effort: "low", by: users(:user_1))
    room_seat.select_model!("anthropic/claude-fable-5.1", by: users(:user_1))

    assert_nil room_seat.reload.reasoning_effort
    assert_equal "high", Agents::ModelSelection.for(@agent, chat: @room_a).reasoning_effort
  end

  test "an effort needs a model that offers it" do
    { "anthropic/claude-fable-5.1" => "Claude Fable 5.1", "default" => "Claude Opus 5.5" }.each do |model, label|
      error = assert_raises(ChatAgent::ModelNotAllowed) { seat(@room_a).select_model!(model, effort: "turbo", by: users(:user_1)) }
      assert_equal "#{label} does not offer \"turbo\" effort; choose low, medium, high, xhigh or max", error.message
    end
    assert_nil seat(@room_a).reload.model_id
  end

  test "a stored effort the model no longer offers gives way to the usual one" do
    seat(@room_a).update_columns(model_id: "anthropic/claude-opus-5.5", reasoning_effort: "retired")
    selection = Agents::ModelSelection.for(@agent, chat: @room_a)
    assert_equal "high", selection.reasoning_effort
    assert_nil selection.seat_effort
  end

  test "Kimi Code runs at the conversation's effort and the one set for an alternative" do
    @agent.update!(model_id: "kimi-code/k3", reasoning_effort: "high", switchable_model_ids: [ "kimi-code/k3.1-pro" ],
      model_efforts: { "kimi-code/k3.1-pro" => "low" })
    assert_equal "high", Agents::ModelSelection.for(@agent, chat: @room_a).reasoning_effort
    seat(@room_a).select_model!("kimi-code/k3.1-pro", by: users(:user_1))
    assert_equal "low", Agents::ModelSelection.for(@agent, chat: @room_a).reasoning_effort
    seat(@room_a).select_model!("kimi-code/k3", effort: "max", by: users(:user_1))
    assert_equal "max", Agents::ModelSelection.for(@agent, chat: @room_a).reasoning_effort
  end

  test "a selection applies to its own room only" do
    seat(@room_a).select_model!("anthropic/claude-fable-5.1", by: users(:user_1))

    assert_equal "anthropic/claude-fable-5.1", Agents::ModelSelection.for(@agent, chat: @room_a).model_id
    assert_equal "anthropic/claude-opus-5.5", Agents::ModelSelection.for(@agent, chat: @room_b).model_id
    assert_equal "anthropic/claude-opus-5.5", Agents::ModelSelection.for(@agent).model_id
  end

  test "the prompt section names the running model, the default and how to switch" do
    seat(@room_a).select_model!("anthropic/claude-fable-5.1", by: users(:user_1))
    text = Agents::ModelSelection.for(@agent, chat: @room_a).prompt_section

    assert_includes text, "You are running on Claude Fable 5.1"
    assert_includes text, "your default model is Claude Opus 5.5"
    assert_includes text, "you cannot change it yourself"
    assert_includes text, "keeps your Chaos session"

    @agent.update!(resident_may_switch_model: true)
    assert_includes Agents::ModelSelection.for(@agent, chat: @room_a).prompt_section, "soulshouse-model #{@room_a.to_param}"
  end

  test "no prompt section when the resident has nothing to switch between" do
    @agent.update!(switchable_model_ids: [])
    assert_nil Agents::ModelSelection.for(@agent, chat: @room_a).prompt_section
  end

  test "a selection that stopped being allowed is a problem, not the default" do
    seat(@room_a).select_model!("anthropic/claude-fable-5.1", by: users(:user_1))
    @agent.update!(switchable_model_ids: [])

    selection = Agents::ModelSelection.for(@agent, chat: @room_a)
    assert_not selection.ok?
    assert_equal "anthropic/claude-fable-5.1", selection.model_id
    assert_nil selection.model
    assert_match(/not on .* list/, selection.as_json[:problem])
  end

  test "select_model! records a platform line and is idempotent" do
    room_seat = seat(@room_a)

    assert_difference -> { @room_a.messages.where(role: "system").count }, 1 do
      assert room_seat.select_model!("anthropic/claude-fable-5.1", by: users(:user_1))
      assert_not room_seat.select_model!("anthropic/claude-fable-5.1", by: users(:user_1))
    end
    line = @room_a.messages.where(role: "system").last
    assert_match(/will run on Claude Fable 5.1 .* from its next turn/, line.content)
    assert_equal "souls.house", line.author_name

    room_seat.select_model!("default", by: @agent)
    assert_nil room_seat.reload.model_id
    assert_match(/will run on its default, Claude Opus 5.5, in this conversation.*instead of Claude Fable 5.1\. Changed by Research Assistant \(the resident\)/, @room_a.messages.where(role: "system").last.content)
  end

  test "select_model! refuses a model off the list" do
    assert_raises(ChatAgent::ModelNotAllowed) do
      seat(@room_a).select_model!("anthropic/claude-haiku-5.5", by: users(:user_1))
    end
    assert_nil seat(@room_a).reload.model_id
  end

end
