require "test_helper"

# A room can say which model a resident starts on in its new conversations.
class RoomModelDefaultTest < ActiveSupport::TestCase

  setup do
    @agent = agents(:research_assistant)
    @other = agents(:code_reviewer)
    @account = @agent.account
    @agent.update!(model_id: "anthropic/claude-opus-5.5", switchable_model_ids: [ "anthropic/claude-fable-5.1" ])
    @build = @account.rooms.create!(name: "Build")
  end

  def new_chat(room: nil, agents: [ @agent, @other ])
    chat = @account.chats.new(model_id: "openrouter/auto", manual_responses: true, room: room)
    chat.agent_ids = agents.map(&:id)
    chat.save!
    chat
  end

  def seat(chat, agent) = ChatAgent.find_by!(chat: chat, agent: agent)

  test "a new conversation in a room seats the resident on the room's model" do
    RoomModelDefault.set!(account: @account, room: @build, agent: @agent, model_id: "anthropic/claude-fable-5.1")

    chat = new_chat(room: @build)
    assert_equal "anthropic/claude-fable-5.1", seat(chat, @agent).model_id
    assert_nil seat(chat, @other).model_id
    assert_equal "anthropic/claude-fable-5.1", Agents::ModelSelection.for(@agent, chat: chat).model_id

    assert_nil seat(new_chat, @agent).model_id, "Main has its own default, unset here"
  end

  test "Main has a default of its own" do
    RoomModelDefault.set!(account: @account, room: nil, agent: @agent, model_id: "anthropic/claude-fable-5.1")

    assert_equal "anthropic/claude-fable-5.1", seat(new_chat, @agent).model_id
    assert_nil seat(new_chat(room: @build), @agent).model_id
  end

  test "a resident joining later starts on the room's model too" do
    RoomModelDefault.set!(account: @account, room: @build, agent: @agent, model_id: "anthropic/claude-fable-5.1")
    chat = new_chat(room: @build, agents: [ @other ])

    chat.agents << @agent
    assert_equal "anthropic/claude-fable-5.1", seat(chat, @agent).model_id
  end

  test "changing the room's default leaves existing conversations alone" do
    chat = new_chat(room: @build)
    RoomModelDefault.set!(account: @account, room: @build, agent: @agent, model_id: "anthropic/claude-fable-5.1")

    assert_nil seat(chat, @agent).model_id
  end

  test "choosing the resident's own default clears the room's" do
    RoomModelDefault.set!(account: @account, room: @build, agent: @agent, model_id: "anthropic/claude-fable-5.1")
    assert_nil RoomModelDefault.set!(account: @account, room: @build, agent: @agent, model_id: "anthropic/claude-opus-5.5")
    assert_equal 0, RoomModelDefault.count
    RoomModelDefault.set!(account: @account, room: @build, agent: @agent, model_id: "anthropic/claude-fable-5.1")
    RoomModelDefault.set!(account: @account, room: @build, agent: @agent, model_id: "default")
    assert_equal 0, RoomModelDefault.count
  end

  test "only a model on the resident's list can be a room default" do
    error = assert_raises(ActiveRecord::RecordInvalid) do
      RoomModelDefault.set!(account: @account, room: @build, agent: @other, model_id: "anthropic/claude-fable-5.1")
    end
    assert_match "list of models for conversations", error.message
  end

  test "a default that stopped being on the list is skipped, and reported" do
    RoomModelDefault.set!(account: @account, room: @build, agent: @agent, model_id: "anthropic/claude-fable-5.1")
    @agent.update!(switchable_model_ids: [])

    assert_nil seat(new_chat(room: @build), @agent).model_id
    assert_match "list of models", RoomModelDefault.sole.as_json["problem"]
  end

  # Mira's and Reed's review of #1394: equal to today's default is still the
  # room's explicit choice, so a later change of default can't split new
  # seats from the ones already seeded.
  test "a successor that happens to be the default is seeded explicitly, and survives a change of default" do
    @agent.update!(switchable_model_ids: [ "anthropic/claude-fable-5.1" ])
    RoomModelDefault.create!(account: @account, room: @build, agent: @agent, model_id: "anthropic/claude-fable-5.1")
    RoomModelDefault.where(room: @build, agent: @agent).update_all(model_id: "anthropic/claude-opus-5")
    seeded = new_chat(room: @build)
    assert_equal "anthropic/claude-opus-5.5", seat(seeded, @agent).model_id

    @agent.update!(model_id: "anthropic/claude-fable-5.1", switchable_model_ids: [ "anthropic/claude-opus-5.5" ])
    assert_equal "anthropic/claude-opus-5.5", seat(new_chat(room: @build), @agent).model_id,
      "a new seat gets what the seeded one got"
    assert_equal "anthropic/claude-opus-5.5", seat(seeded, @agent).model_id
  end

  test "a room's choice that becomes the default stays the room's choice" do
    RoomModelDefault.set!(account: @account, room: @build, agent: @agent, model_id: "anthropic/claude-fable-5.1")
    @agent.update!(model_id: "anthropic/claude-fable-5.1", switchable_model_ids: [ "anthropic/claude-opus-5.5" ])
    seeded = new_chat(room: @build)
    assert_equal "anthropic/claude-fable-5.1", seat(seeded, @agent).model_id

    # Editing only the effort, back to usual included, keeps the model named.
    [ "default", "max" ].each do |effort|
      RoomModelDefault.set!(account: @account, room: @build, agent: @agent, model_id: "anthropic/claude-fable-5.1", effort: effort)
      assert_equal "anthropic/claude-fable-5.1", RoomModelDefault.find_by!(room: @build, agent: @agent).model_id
    end

    @agent.update!(model_id: "anthropic/claude-opus-5.5", switchable_model_ids: [ "anthropic/claude-fable-5.1" ])
    seeded = seat(new_chat(room: @build), @agent)
    assert_equal [ "anthropic/claude-fable-5.1", "max" ], [ seeded.model_id, seeded.reasoning_effort ]

    RoomModelDefault.set!(account: @account, room: @build, agent: @agent, model_id: "default", effort: "max")
    assert_nil RoomModelDefault.find_by!(room: @build, agent: @agent).model_id, "choosing Default still unpins"
  end

  # Daniel, jyyWaj: Mira on Astra everywhere, medium where things get built and
  # high where people think.
  test "a room can set an effort and leave the model to the resident" do
    RoomModelDefault.set!(account: @account, room: @build, agent: @agent, model_id: "default", effort: "max")
    chat = new_chat(room: @build)
    assert_nil seat(chat, @agent).model_id, "still follows the resident's default"
    selection = Agents::ModelSelection.for(@agent, chat: chat)
    assert_equal [ "anthropic/claude-opus-5.5", "max" ], [ selection.model_id, selection.reasoning_effort ]
    assert_not_equal "max", Agents::ModelSelection.for(@agent, chat: new_chat).reasoning_effort

    assert_equal [ nil, "max", "Claude Opus 5.5", nil ],
      RoomModelDefault.sole.as_json.values_at("model_id", "reasoning_effort", "label", "problem")
    assert_nil RoomModelDefault.set!(account: @account, room: @build, agent: @agent, model_id: "default")
    assert_equal 0, RoomModelDefault.count
  end

  test "a room's effort beats the resident's own for the model, and a thread's choice beats the room's" do
    @agent.update!(model_efforts: { "anthropic/claude-fable-5.1" => "low" })
    RoomModelDefault.set!(account: @account, room: @build, agent: @agent, model_id: "anthropic/claude-fable-5.1", effort: "xhigh")
    chat = new_chat(room: @build)
    assert_equal "xhigh", Agents::ModelSelection.for(@agent, chat: chat).reasoning_effort

    seat(chat, @agent).select_model!("anthropic/claude-fable-5.1", effort: "medium", by: users(:user_1))
    assert_equal "medium", Agents::ModelSelection.for(@agent, chat: chat).reasoning_effort
    seat(chat, @agent).select_model!("anthropic/claude-fable-5.1", by: users(:user_1))
    assert_equal "low", Agents::ModelSelection.for(@agent, chat: chat).reasoning_effort
  end

  test "an effort the room's model does not offer is refused, and one that stopped being offered is skipped and reported" do
    assert_raises(ActiveRecord::RecordInvalid) do
      RoomModelDefault.set!(account: @account, room: @build, agent: @agent, model_id: "default", effort: "turbo")
    end
    RoomModelDefault.set!(account: @account, room: @build, agent: @agent, model_id: "default", effort: "max")
    @agent.update!(model_id: "google/gemini-4-neon", switchable_model_ids: [], reasoning_effort: "medium")

    assert_nil seat(new_chat(room: @build), @agent).reasoning_effort
    assert_match 'does not offer "max" effort', RoomModelDefault.sole.as_json["problem"]
  end

  test "a room model that left the list takes its effort with it" do
    RoomModelDefault.set!(account: @account, room: @build, agent: @agent, model_id: "anthropic/claude-fable-5.1", effort: "max")
    @agent.update!(switchable_model_ids: [])
    assert_equal [ nil, nil ], seat(new_chat(room: @build), @agent).then { |s| [ s.model_id, s.reasoning_effort ] }
  end

  test "one default per resident per room, Main included" do
    RoomModelDefault.set!(account: @account, room: nil, agent: @agent, model_id: "anthropic/claude-fable-5.1")
    duplicate = RoomModelDefault.new(account: @account, room: nil, agent: @agent, model_id: "anthropic/claude-fable-5.1")
    assert_not duplicate.valid?
    assert_raises(ActiveRecord::RecordNotUnique) { duplicate.save!(validate: false) }
  end

  test "a room or resident from another account is refused" do
    stranger = agents(:other_account_agent)
    record = RoomModelDefault.new(account: @account, room: nil, agent: stranger, model_id: "anthropic/claude-fable-5.1")
    assert_not record.valid?
    assert record.errors.key?(:agent)
  end

  test "removing the room removes its defaults" do
    RoomModelDefault.set!(account: @account, room: @build, agent: @agent, model_id: "anthropic/claude-fable-5.1")
    @build.destroy!
    assert_equal 0, RoomModelDefault.count
  end

end
