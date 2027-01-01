require "test_helper"
require "webmock/minitest"

# A paid model selected for one seat (jNyPne): chosen by a person, offered
# only there, dispatched on its own lane through the house gateway, and
# refused for any turn that wasn't a person's.
class ExternalAgentResponseRequestPaidSelectionTest < ActiveSupport::TestCase

  KIMI = "moonshotai/kimi-k3.1-pro".freeze
  PAID_KIMI = "paid/moonshotai/kimi-k3.1-pro".freeze

  setup do
    @agent = agents(:research_assistant)
    @agent.update!(
      model_id: "anthropic/claude-opus-5.5", paid_model_ids: [ KIMI ], runtime: "external", uuid: SecureRandom.uuid_v7,
      endpoint_url: "https://agent.example.com", trigger_bearer_token: "tr_valid", health_state: "healthy",
      consecutive_health_failures: 0
    )
    @agent.account.update_columns(openrouter_api_key: "sk-or-own")
    Setting.instance.update!(paid_fallback_enabled: true)
    @owner = users(:user_1)
    @policy = ResidentFallbackPolicy.create!(agent: @agent, cap_usd: 5, paid_selection_enabled: true,
      paid_selection_enabled_by_user: @owner, paid_selection_enabled_at: Time.current)
    @chat = @agent.account.chats.new(model_id: "openrouter/auto", title: "Kimi trial", manual_responses: true)
    @chat.agent_ids = [ @agent.id ]
    @chat.save!
    @seat = ChatAgent.find_by!(chat: @chat, agent: @agent)
    @opus = Agents::Sandbox.chaos_model_for(@agent)
  end

  def ok_body(provider, model)
    { status: "ok", returncode: 0, stdout: "", stderr: "", telemetry: { runtime: { provider: provider, model: model } } }.to_json
  end

  def dispatch(kinds, message_dispatch: nil, hint: kinds)
    interaction = AgentRuntimeInteraction.reserve!(agent: @agent, chat: @chat, wake_source_kinds: kinds,
      message_dispatch: message_dispatch)
    yield interaction if block_given?
    result = ResidentTurn.stub(:enabled?, false) do
      ExternalAgentResponseRequest.new(agent: @agent, chat: @chat, interaction: interaction, wake_source_kinds: hint).call
    end
    [ interaction.reload, result ]
  end

  # A person's message wakes the seat on its own; these tests drive the run.
  def settle_runs
    @chat.agent_runtime_interactions.where(finished_at: nil).update_all(finished_at: Time.current, execution_state: "cancelled")
  end

  def assert_refused(interaction, result)
    assert_equal 409, result[:status], result.inspect
    assert_equal "failed", interaction.execution_state
    assert_equal "paid_selection_unavailable", interaction.failure_category
  end

  test "offered only on a seat's own list, with its rate, while the owner's opt-in is on" do
    seat_choices = @agent.model_choices(paid: true)
    kimi = seat_choices.find { |choice| choice[:model_id] == PAID_KIMI }
    assert_equal({ model_id: PAID_KIMI, label: "Kimi K3.1 Pro (paid per use)", paid: true,
      rate: "$2 in / $10 out per M tokens" }, kimi)
    assert_not_includes @agent.model_choices.map { |choice| choice[:model_id] }, PAID_KIMI, "rooms, rhythms, the default"
    assert_includes Agents::ModelSelection.for(@agent, chat: @chat).as_json[:choices], kimi.merge(efforts: %w[none high])

    @policy.update!(paid_selection_enabled: false)
    assert_not_includes @agent.reload.model_choices(paid: true).map { |choice| choice[:model_id] }, PAID_KIMI
  end

  test "a person may select it, and the room is told who pays; a resident may not, and no rhythm or room default may" do
    error = assert_raises(ChatAgent::ModelNotAllowed) { @seat.select_model!(PAID_KIMI, by: @agent) }
    assert_match "can only be chosen by a person", error.message
    assert_match "can only be chosen by a person", @agent.model_selection_problem(PAID_KIMI).to_s

    assert @seat.select_model!(PAID_KIMI, by: @owner)
    line = @chat.messages.where(role: "system").last.content
    assert_includes line, "will run on Kimi K3.1 Pro (paid per use) at the usual high effort in this conversation"
    assert_includes line, "billed to the account's OpenRouter key at API rates ($2 in / $10 out per M tokens), not the subscription"
  end

  test "a person's turn runs on its own lane through the house gateway with no paid key in reach; switching back resumes the subscription lane" do
    @seat.select_model!(PAID_KIMI, by: @owner)
    sent = []
    stub_request(:post, "https://agent.example.com/trigger")
      .with { |request| sent << JSON.parse(request.body) }
      .to_return { |request| body = JSON.parse(request.body); { status: 200, body: ok_body(body["provider"], body["model"]) } }

    paid, = dispatch([ "human" ])
    paid_request = sent.last
    assert_equal [ "house", PAID_KIMI, "api_key", true ],
      paid_request.values_at("provider", "model", "auth_mode", "paid_fallback")
    lane = "#{@agent.uuid}-#{@chat.id}-paid-moonshotai-kimi-k3-1-pro"
    assert_equal lane, paid_request["session_id"]
    assert_equal [ lane, "house", PAID_KIMI ], [ paid.session_id, paid.provider, paid.model ]
    assert_includes paid_request["request"], "Paid model: this conversation selected Kimi K3.1 Pro (paid per use)"
    assert_includes paid_request["request"], "not your subscription"

    # A second paid turn resumes the same lane.
    second, = dispatch([ "human" ])
    assert_equal lane, second.session_id

    @seat.select_model!("default", by: @owner)
    back, = dispatch([ "human" ])
    assert_equal "#{@agent.uuid}-#{@chat.id}", sent.last["session_id"]
    assert_equal @opus, sent.last["model"]
    assert_nil sent.last["paid_fallback"]
    assert_not_equal "house", back.provider
  end

  test "a resident's handoff, a schedule or an unknown wake on a paid seat is refused in the room and nothing runs" do
    @seat.select_model!(PAID_KIMI, by: @owner)
    stub = stub_request(:post, "https://agent.example.com/trigger")
    notices = [ [ "peer" ], [ "scheduled" ], [] ].map do |kinds|
      interaction, result = dispatch(kinds)
      assert_equal 409, result[:status], [ kinds, result ].inspect
      assert_equal "failed", interaction.execution_state
      assert_equal "paid_selection_unavailable", interaction.response_body["error_kind"]
      assert_equal "paid_selection_unavailable", interaction.failure_category
      interaction.failure_notice_message
    end
    assert_not_requested stub
    assert_includes notices.first.content, "a paid model answers only a person's turn"
    contents = @chat.messages.kept.order(:created_at).pluck(:content)
    assert_empty contents.each_cons(2).select { |a, b| a == b }, "a refusal straight after the same one adds no identical line"
  end

  test "dispatch asks the gateway's own question: mixed provenance, a real rhythm or commitment, and a caller's hint over blank provenance are refused" do
    @seat.select_model!(PAID_KIMI, by: @owner)
    stub = stub_request(:post, "https://agent.example.com/trigger")

    assert_refused(*dispatch([ "human", "peer" ]))

    message = @chat.messages.create!(role: "user", user: @owner, content: "A rhythm's opening")
    settle_runs
    rhythm = MessageDispatch.find_by(message: message) || MessageDispatch.accept!(message: message, target_agent_ids: [ @agent.id ])
    rhythm.update_columns(kind: "rhythm")
    # A bare rhythm row isn't deliverable without its occurrence; the claim
    # is not what's under test here, the paid check after it is.
    assert_refused(*dispatch([ "human" ], message_dispatch: rhythm) { |run| run.define_singleton_method(:claim_dispatch!) { true } })

    commitment = Commitment.create!(agent: @agent, source_chat: @chat, text: "Come back to the trial", due_at: 1.minute.from_now)
    assert_refused(*dispatch([ "human" ]) { |run|
      commitment.update_columns(wake_interaction_id: run.id)
      run.define_singleton_method(:claim_dispatch!) { true }
    })

    # Blank persisted provenance: the caller's "human" hint doesn't stand in.
    assert_refused(*dispatch([], hint: [ "human" ]))
    assert_not_requested stub
  end

  test "a matching last line of another role still lets the refusal be recorded, with no second line" do
    @seat.select_model!(PAID_KIMI, by: @owner)
    stub_request(:post, "https://agent.example.com/trigger")
    text = "#{@agent.name} did not respond: Kimi K3.1 Pro (paid per use) is selected in this conversation, and a paid " \
      "model answers only a person's turn, not a rhythm, another resident or a scheduled wake. Choose another model " \
      "from #{@agent.name}'s button for those."
    @chat.messages.create!(role: "user", user: @owner, content: text)
    settle_runs
    before = @chat.messages.count

    interaction, result = dispatch([ "peer" ])
    assert_refused(interaction, result)
    assert_nil interaction.failure_notice_message
    assert_equal before, @chat.messages.count
  end

  test "with the owner's opt-in off, a paid seat is refused as an unavailable selection, never run on another model" do
    @seat.select_model!(PAID_KIMI, by: @owner)
    @policy.update!(paid_selection_enabled: false)
    stub = stub_request(:post, "https://agent.example.com/trigger")
    interaction, result = dispatch([ "human" ])
    assert_not_requested stub
    assert_equal 409, result[:status]
    assert_match "needs the owner to turn on paid models", @chat.messages.where(role: "system").last.content
    assert_equal "failed", interaction.execution_state
  end

end
