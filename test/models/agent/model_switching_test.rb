require "test_helper"

class Agent::ModelSwitchingTest < ActiveSupport::TestCase

  setup do
    @agent = agents(:research_assistant)
    @agent.update!(model_id: "anthropic/claude-opus-5.5")
  end

  test "allowlist accepts a same-provider catalogue model and drops the default" do
    @agent.update!(switchable_model_ids: [ "anthropic/claude-fable-5.1", "anthropic/claude-opus-5.5", " anthropic/claude-fable-5.1 " ])

    assert_equal [ "anthropic/claude-fable-5.1" ], @agent.switchable_model_ids
    assert_equal [ "anthropic/claude-opus-5.5", "anthropic/claude-fable-5.1" ], @agent.model_choices.map { |c| c[:model_id] }
    assert @agent.model_switching_available?
  end

  test "allowlist refuses another provider family and unknown models" do
    @agent.switchable_model_ids = [ "openai/gpt-6-astra", "anthropic/not-a-model" ]

    assert_not @agent.valid?
    messages = @agent.errors[:switchable_model_ids].join(" ")
    assert_match(/different provider/, messages)
    assert_match(/not in the model catalogue/, messages)
  end

  test "changing the default does not block an unrelated save, but the stale entry is reported" do
    @agent.update!(switchable_model_ids: [ "anthropic/claude-fable-5.1" ])
    @agent.update!(model_id: "openai/gpt-6.1-sol")

    @agent.update!(name: "Renamed")
    assert_match(/different provider/, @agent.model_selection_problem("anthropic/claude-fable-5.1"))
    assert_equal [ "openai/gpt-6.1-sol" ], @agent.model_choices.map { |c| c[:model_id] }
  end

  test "changing the allowlist fires no model-change notice" do
    assert_no_difference "Notice.count" do
      @agent.update!(switchable_model_ids: [ "anthropic/claude-fable-5.1" ])
    end
  end

  test "model_efforts keeps an effort only for listed alternatives" do
    @agent.update!(model_id: "anthropic/claude-opus-5.5", switchable_model_ids: [ "anthropic/claude-fable-5.1" ],
      model_efforts: { "anthropic/claude-fable-5.1" => "max", "anthropic/claude-opus-5.5" => "low", "anthropic/claude-haiku-5.5" => "low" })
    assert_equal({ "anthropic/claude-fable-5.1" => "max" }, @agent.reload.model_efforts)

    @agent.update!(model_efforts: { "anthropic/claude-fable-5.1" => "default" })
    assert_empty @agent.model_efforts

    @agent.update!(model_efforts: { "anthropic/claude-fable-5.1" => "max" })
    @agent.update!(switchable_model_ids: [])
    assert_empty @agent.model_efforts
  end

  test "an effort the model does not offer is refused" do
    @agent.assign_attributes(model_id: "anthropic/claude-opus-5.5", switchable_model_ids: [ "anthropic/claude-fable-5.1" ],
      model_efforts: { "anthropic/claude-fable-5.1" => "turbo" })
    assert_not @agent.valid?
    assert_match(/Claude Fable 5.1 does not offer "turbo" effort/, @agent.errors[:model_efforts].join)
  end

end
