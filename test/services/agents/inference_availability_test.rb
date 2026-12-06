require "test_helper"

module Agents
  class InferenceAvailabilityTest < ActiveSupport::TestCase

    setup do
      @agent = agents(:research_assistant)
      @agent.model_id = "openai/gpt-6-sol"
      @agent.provider_auth_modes = {}
      @agent.provider_connections = {}
      @agent.account.assign_attributes(use_system_ai_credentials: false)
      Account::AI_PROVIDERS.each_key { |provider| @agent.account.public_send("#{provider}_api_key=", nil) }
    end

    test "house route needs no personal key and never falls through on exhaustion" do
      @agent.save!
      @agent.update!(model_id: HouseInference::Offering::DEEPSEEK_MODEL_ID)
      grant = HouseInferenceGrant.assign!(@agent, users(:user_1))
      HouseInference::Offering.stub(:configured?, true) do
        assert InferenceAvailability.available?(@agent)
        assert_equal({ provider: "house", model: @agent.model_id }, Sandbox.chaos_selection_for(@agent))
        assert_empty Sandbox.new(@agent).send(:provider_env_args)
        grant.house_inference_calls.create!(month: HouseInference::Offering.month, model_id: @agent.model_id,
          provider_route: "fireworks/us", charge_usd: 10, status: "settled")
        @agent.account.openrouter_api_key = "must-not-be-used"
        assert_not InferenceAvailability.available?(@agent)
        assert_equal "house", Sandbox.chaos_provider_for(@agent)
      end
    end

    test "no credentials and unrelated provider keys cannot fund the selected model" do
      assert_not InferenceAvailability.available?(@agent)
      @agent.account.anthropic_api_key = "test-anthropic"
      assert_not InferenceAvailability.available?(@agent)
    end

    test "Kimi Code needs its own key and never falls through to an OpenRouter key" do
      @agent.model_id = "kimi-code/k3.1-pro"
      @agent.account.openrouter_api_key = "test-router"
      assert_not InferenceAvailability.available?(@agent)
      assert_includes InferenceAvailability.setup_message(@agent), "Kimi Code Console"
      assert_equal "kimi", Sandbox.chaos_provider_for(@agent)
      @agent.account.moonshot_api_key = "test-code-key"
      assert InferenceAvailability.available?(@agent)
      assert_nil InferenceAvailability.setup_message(@agent)
      @agent.account.moonshot_api_key = "<missing>"
      assert_not InferenceAvailability.available?(@agent)
    end

    test "account direct key selects and funds the same sandbox route" do
      Account.stub(:system_ai_api_key, nil) do
        @agent.account.openai_api_key = "test-openai"
        assert_equal "openai", Sandbox.chaos_provider_for(@agent)
        assert InferenceAvailability.available?(@agent)
      end
    end

    test "openrouter key funds models without a direct route" do
      @agent.model_id = "deepseek/deepseek-v4.1-flash"
      @agent.account.openai_api_key = "test-openai"
      assert_not InferenceAvailability.available?(@agent)
      @agent.account.openrouter_api_key = "test-router"
      assert InferenceAvailability.available?(@agent)
    end

    test "system keys are usable only when account fallback is enabled" do
      Account.stub(:system_ai_api_key, "test-system") do
        assert_not InferenceAvailability.available?(@agent)
        assert_equal "openrouter", Sandbox.chaos_provider_for(@agent)
        @agent.account.use_system_ai_credentials = true
        assert_equal "openai", Sandbox.chaos_provider_for(@agent)
        assert InferenceAvailability.available?(@agent)
      end
    end

    test "placeholder keys do not count" do
      @agent.account.openrouter_api_key = "<missing>"
      @agent.account.openai_api_key = "<missing>"
      assert_not InferenceAvailability.available?(@agent)
    end

    test "only connected selected OAuth works and stale OAuth does not pretend to fall through" do
      @agent.provider_auth_modes = { openai: "oauth_account" }.stringify_keys
      assert_not InferenceAvailability.available?(@agent)
      assert_not InferenceAvailability.oauth_sign_in_expired?(@agent)
      @agent.provider_connections = { "openai" => { "status" => "connected" } }
      assert InferenceAvailability.available?(@agent)
      assert_not InferenceAvailability.oauth_sign_in_expired?(@agent)
      @agent.provider_connections = { "openai" => { "status" => "expired" } }
      @agent.account.openai_api_key = "test-openai"
      assert_not InferenceAvailability.available?(@agent)
      assert InferenceAvailability.oauth_sign_in_expired?(@agent)
      assert_includes InferenceAvailability.setup_message(@agent), "provider sign-in has expired"
    end

    test "OAuth for another model is not a credential for this model" do
      @agent.provider_auth_modes = { "anthropic" => "oauth_account" }
      @agent.provider_connections = { "anthropic" => { "status" => "connected" } }
      assert_not InferenceAvailability.available?(@agent)
    end

    test "scheduled refusal names the missing setup and stays nil once the route is funded" do
      refusal = InferenceAvailability.scheduled_refusal(@agent)
      assert_equal "needs_setup", refusal["error_kind"]
      assert_equal "error", refusal["status"]
      assert_equal InferenceAvailability::MISSING_CREDENTIALS_MESSAGE, refusal["error"]

      Account.stub(:system_ai_api_key, nil) do
        @agent.account.openai_api_key = "test-openai"
        assert_nil InferenceAvailability.scheduled_refusal(@agent)
      end
    end

    test "a scheduled refusal for a spent house allowance carries the gateway's code; a missing key does not" do
      assert_nil InferenceAvailability.scheduled_refusal(@agent)["refusal_code"]

      @agent.update!(model_id: HouseInference::Offering::DEEPSEEK_MODEL_ID)
      grant = HouseInferenceGrant.assign!(@agent, users(:user_1))
      grant.house_inference_calls.create!(month: HouseInference::Offering.month, model_id: @agent.model_id,
        provider_route: "fireworks/us", charge_usd: 10, status: "settled")
      HouseInference::Offering.stub(:configured?, true) do
        refusal = InferenceAvailability.scheduled_refusal(@agent)
        assert_equal "needs_setup", refusal["error_kind"]
        assert_equal "house_allowance_exhausted", refusal["refusal_code"]
      end
    end

  end
end
