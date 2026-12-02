require "test_helper"

# Paid models a conversation selects (jNyPne): their own consent, the
# fallback's ledger and cap, a person's turns only.
class ResidentFallback::SelectionTest < ActiveSupport::TestCase

  KIMI = "moonshotai/kimi-k3.1-pro".freeze
  PAID_KIMI = "paid/moonshotai/kimi-k3.1-pro".freeze

  setup do
    @agent = agents(:research_assistant)
    @agent.account.update_columns(openrouter_api_key: "sk-or-own")
    @agent.update!(paid_model_ids: [ KIMI ])
    @chat = @agent.account.chats.create!(title: "Paid selection", manual_responses: true, agents: [ @agent ])
    Setting.instance.update!(paid_fallback_enabled: true)
    @owner = users(:user_1)
    # Automatic fallback off, paid selection on: the two consents are separate.
    @policy = ResidentFallbackPolicy.create!(agent: @agent, enabled: false, cap_usd: 1,
      paid_selection_enabled: true, paid_selection_enabled_by_user: @owner, paid_selection_enabled_at: Time.current)
    @run = human_run
    @input = { "model" => PAID_KIMI, "stream" => false, "max_tokens" => 1_000,
      "messages" => [ { "role" => "user", "content" => "hello" } ] }
  end

  def human_run(kinds: [ "human" ])
    run = AgentRuntimeInteraction.reserve!(agent: @agent, chat: @chat, wake_source_kinds: kinds)
    run.update!(provider: "house", model: PAID_KIMI, session_id: ResidentFallback::Selection.session_id(@agent, @chat, PAID_KIMI))
    run
  end

  def upstream(body: nil, status: "200")
    sent = []
    response = Net::HTTPResponse::CODE_TO_OBJ.fetch(status).new("1.1", status, "test")
    response.define_singleton_method(:read_body) { |&block| [ body.to_s ].each(&block) }
    http = Object.new
    %w[use_ssl open_timeout read_timeout write_timeout max_retries].each { |name| http.define_singleton_method("#{name}=") { |_| } }
    http.define_singleton_method(:start) { @started = true }
    http.define_singleton_method(:started?) { @started == true }
    http.define_singleton_method(:finish) { @started = false }
    http.define_singleton_method(:request) do |request, &block|
      sent << { authorization: request["Authorization"], body: JSON.parse(request.body) }
      block.call(response)
    end
    HouseInference::Offering.stub(:key, "sk-or-house") do
      Net::HTTP.stub(:new, http) { yield sent }
    end
    sent
  end

  def gateway(run: @run) = ResidentFallback::SelectionGateway.new(agent: @agent, input: @input, run_id: run.id.to_s)

  def completion(cost: 0.01, provider: "Moonshot AI")
    JSON.generate({ "id" => "gen-k", "provider" => provider,
      "choices" => [ { "message" => { "role" => "assistant", "content" => "hi" } } ],
      "usage" => { "cost" => cost, "is_byok" => true, "cost_details" => { "upstream_inference_cost" => 0.02 } } })
  end

  test "serves a person's turn on the account's own key, pinned to Moonshot at the mxfp4 price, and records the run and provider" do
    sent = upstream(body: completion) { gateway.call }
    assert_equal "Bearer sk-or-own", sent.sole[:authorization]
    assert_equal KIMI, sent.sole[:body]["model"]
    assert_equal({ "only" => [ "moonshotai" ], "allow_fallbacks" => false, "require_parameters" => true,
      "max_price" => { "prompt" => 2, "completion" => 10 }, "data_collection" => "deny" }, sent.sole[:body]["provider"])
    call = ResidentFallbackCall.sole
    assert_equal [ "selection", @run.id, "Moonshot AI", "settled", nil ],
      [ call.purpose, call.agent_runtime_interaction_id, call.upstream_provider, call.status, call.resident_fallback_turn_id ]
    assert_equal BigDecimal("0.03"), call.charge_usd
  end

  test "the provider that answered a streamed call is recorded too" do
    @input["stream"] = true
    events = [ { "id" => "gen-s", "provider" => "Moonshot AI", "choices" => [ { "delta" => { "content" => "hi" } } ] },
      { "id" => "gen-s", "provider" => "Moonshot AI", "choices" => [],
        "usage" => { "cost" => 0.01, "is_byok" => true, "cost_details" => { "upstream_inference_cost" => 0.02 } } } ]
    body = events.map { |event| "data: #{JSON.generate(event)}\n\n" }.join + "data: [DONE]\n\n"
    upstream(body: body) { gateway.call { |_chunk| } }
    assert_equal [ "settled", "Moonshot AI" ], ResidentFallbackCall.sole.slice(:status, :upstream_provider).values
  end

  test "the paid opt-in is read again at every call: off between two calls of one turn, the next is refused, even with the fallback on" do
    upstream(body: completion) { gateway.call }
    @policy.update!(enabled: true, model_id: "anthropic/claude-sonnet-5", enabled_by_user: @owner, enabled_at: Time.current,
      paid_selection_enabled: false)
    sent = nil
    error = assert_raises(HouseInference::Error) { sent = upstream(body: completion) { gateway.call } }
    assert_equal [ "paid_selection_unavailable", 403 ], [ error.code, error.status ]
    assert_match "turn on paid models", error.message
    assert_equal 1, ResidentFallbackCall.count, "nothing more was admitted"
    assert_nil sent
  end

  test "the fallback's opt-in never stands in for the paid one" do
    @policy.update!(paid_selection_enabled: false, enabled: true, model_id: "anthropic/claude-sonnet-5",
      enabled_by_user: @owner, enabled_at: Time.current)
    error = assert_raises(HouseInference::Error) { upstream(body: completion) { gateway.call } }
    assert_equal "paid_selection_unavailable", error.code
    error = assert_raises(ResidentFallback::Decision::Refused) do
      ResidentFallback::Decision.admit_call!(@agent, input_bound_tokens: 10, max_output_tokens: 10, model_id: KIMI, purpose: "selection")
    end
    assert_equal "paid_selection_unavailable", error.code
    assert_equal 0, ResidentFallbackCall.count
  end

  test "and the paid opt-in never turns on the automatic fallback" do
    assert_predicate ResidentFallback::Decision.for(@agent), :off?
    error = assert_raises(ResidentFallback::Decision::Refused) do
      ResidentFallback::Decision.admit_call!(@agent, input_bound_tokens: 10, max_output_tokens: 10)
    end
    assert_equal "fallback_off", error.code
  end

  test "only a person's turn: a resident's handoff, a schedule or an unknown wake is refused, as is a finished run or another model's" do
    [ [ "peer" ], [ "scheduled" ], [], [ "human", "peer" ] ].each do |kinds|
      @run.update!(finished_at: Time.current)
      run = human_run(kinds: kinds)
      error = assert_raises(HouseInference::Error, kinds.inspect) { upstream(body: completion) { gateway(run: run).call } }
      assert_equal "paid_selection_unavailable", error.code
      @run = run
    end
    @run.update!(finished_at: Time.current)
    error = assert_raises(HouseInference::Error) { upstream(body: completion) { gateway(run: @run).call } }
    assert_equal "paid_selection_unavailable", error.code
    run = human_run
    run.update!(model: "paid/anthropic/claude-opus-5.5")
    error = assert_raises(HouseInference::Error) { upstream(body: completion) { gateway(run: run).call } }
    assert_equal "paid_selection_unavailable", error.code, "a run dispatched on another model can't borrow this one"
    assert_equal 0, ResidentFallbackCall.count
  end

  test "a model taken off the resident's paid list stops at the next call" do
    @agent.update!(paid_model_ids: [])
    error = assert_raises(HouseInference::Error) { upstream(body: completion) { gateway.call } }
    assert_equal "paid_selection_unavailable", error.code
    assert_match "not on", error.message
  end

  test "one budget: the fallback's pending reservation counts against a selection, and a selection's against the fallback" do
    @policy.update!(enabled: true, model_id: "anthropic/claude-sonnet-5", enabled_by_user: @owner, enabled_at: Time.current)
    # Sonnet 5: 100k in + 20k out reserves $0.636 of the $1 cap, still pending.
    fallback = ResidentFallback::Decision.admit_call!(@agent, input_bound_tokens: 100_000, max_output_tokens: 20_000)
    # Kimi: 100k in + 20k out reserves 0.212 + 0.212 = $0.424; 0.636 + 0.424 > 1.
    error = assert_raises(ResidentFallback::Decision::Refused) do
      ResidentFallback::Decision.admit_call!(@agent, input_bound_tokens: 100_000, max_output_tokens: 20_000, model_id: KIMI,
        purpose: "selection", interaction: @run)
    end
    assert_equal "fallback_cap_reached", error.code
    assert_match "paid models and fallback share one cap", error.message

    fallback.settle!(BigDecimal("0.1"), source: "openrouter_usage_cost")
    selection = ResidentFallback::Decision.admit_call!(@agent, input_bound_tokens: 100_000, max_output_tokens: 20_000,
      model_id: KIMI, purpose: "selection", interaction: @run)
    assert_equal BigDecimal("0.424"), selection.reservation_usd
    # 0.1 + 0.424 pending leaves 0.476: the fallback's next 0.636 can't fit.
    error = assert_raises(ResidentFallback::Decision::Refused) do
      ResidentFallback::Decision.admit_call!(@agent, input_bound_tokens: 100_000, max_output_tokens: 20_000)
    end
    assert_equal "fallback_cap_reached", error.code
  end

  test "a cap refusal stops the call before anything goes out" do
    @input["max_tokens"] = 32_000
    @input["messages"] = [ { "role" => "user", "content" => "x" * 600_000 } ]
    sent = nil
    error = assert_raises(HouseInference::Error) { sent = upstream(body: completion) { gateway.call } }
    assert_equal [ "fallback_cap_reached", 402 ], [ error.code, error.status ]
    assert_nil sent
    assert_equal 0, ResidentFallbackCall.count
  end

  test "nothing on this house, for imported homes, without a cap or without the account's own key" do
    checks = {
      -> { Setting.instance.update!(paid_fallback_enabled: false) } => "not available on this house",
      -> { @agent.account.update_columns(openrouter_api_key: nil) } => "own OpenRouter key"
    }
    checks.each do |change, reason|
      change.call
      assert_match reason, ResidentFallback::Selection.problem(@agent.reload).to_s
      Setting.instance.update!(paid_fallback_enabled: true)
      @agent.account.update_columns(openrouter_api_key: "sk-or-own")
    end
    @agent.stub(:imported_home?, true) do
      assert_match "imported homes", ResidentFallback::Selection.problem(@agent).to_s
    end
    assert_not @policy.update(cap_usd: nil)
    assert_includes @policy.errors.full_messages.to_sentence, "must be set to turn paid models on"
  end

  test "the Kimi reservation covers the dearest rate its pinned route can bill" do
    config = ResidentFallback::Models.find(KIMI)
    prices = ResidentFallback::Models::ROUTE_PRICES.fetch(KIMI)
    assert_operator config[:reservation_rate][:prompt], :>=, prices[:input].max * ResidentFallback::Models::FEE_FACTOR
    assert_operator config[:reservation_rate][:completion], :>=, prices[:output].max * ResidentFallback::Models::FEE_FACTOR
    assert_equal "$2 in / $10 out per M tokens", ResidentFallback::Models.rate_label(KIMI)
  end

end
