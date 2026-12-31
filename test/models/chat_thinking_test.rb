require "test_helper"

class ChatThinkingTest < ActiveSupport::TestCase

  test "Kimi Code subscription catalogue uses exact IDs without remapping Moonshot" do
    provider_ids = %w[k3.1-pro k3.1-pro-highspeed k3 k3-256k kimi-for-coding kimi-for-coding-highspeed]
    models = Chat::MODELS.select { |model| model[:model_id].start_with?("kimi-code/") }

    assert_equal provider_ids.map { |id| "kimi-code/#{id}" }, models.pluck(:model_id)
    assert_equal provider_ids, models.pluck(:provider_model_id)
    assert_equal [ "Kimi Code subscription" ], models.pluck(:group).uniq
    models.each { |model| assert Chat.supports_thinking?(model[:model_id]), model[:model_id] }

    Chat::MODELS.select { |model| model[:model_id].start_with?("moonshotai/") }.each do |model|
      assert_nil model[:provider_model_id], model[:model_id]
    end
  end

  test "Kimi Code exposes only model-preserving efforts and documented defaults" do
    {
      "k3.1-pro" => "high", "k3.1-pro-highspeed" => "high",
      "k3" => "high", "k3-256k" => "high", "kimi-for-coding" => "max"
    }.each do |id, default|
      config = Chat.reasoning_effort_config("kimi-code/#{id}")
      assert_equal default, config[:default], id
      assert_equal %w[low high max], config[:options].pluck(:value), id
    end

    fixed = Chat.reasoning_effort_config("kimi-code/kimi-for-coding-highspeed")
    assert_equal "high", fixed[:default]
    assert_equal [ "high" ], fixed[:options].pluck(:value)
    assert_equal [ "On (fixed)" ], fixed[:options].pluck(:label)
    assert_nil Chat.reasoning_effort_config("kimi-code/not-a-model")
  end

  test "September additions have provider groups and catalog reasoning controls" do
    {
      "openai/gpt-6-astra-pro" => [ "OpenAI", %w[low medium high xhigh max] ],
      "openai/gpt-6-sol" => [ "OpenAI", %w[none low medium high xhigh max] ],
      "openai/gpt-6-sol-pro" => [ "OpenAI", %w[none low medium high xhigh max] ],
      "openai/gpt-6.1-terra" => [ "OpenAI", %w[none low medium high xhigh max] ],
      "openai/gpt-6.3-astra" => [ "OpenAI", %w[low medium high xhigh max] ],
      "openai/gpt-6.2-astra" => [ "OpenAI", %w[low medium high xhigh max] ],
      "openai/gpt-6.2-sol" => [ "OpenAI", %w[low medium high xhigh max] ],
      "openai/gpt-6-luna" => [ "OpenAI", %w[none low medium high xhigh max] ],
      "openai/gpt-6-luna-pro" => [ "OpenAI", %w[none low medium high xhigh max] ],
      "anthropic/claude-opus-5.6" => [ "Anthropic", %w[low medium high xhigh max] ],
      "anthropic/claude-sonnet-5.6" => [ "Anthropic", %w[low medium high xhigh max] ],
      "anthropic/claude-opus-5.5" => [ "Anthropic", %w[low medium high xhigh max] ],
      "anthropic/claude-fable-5.2" => [ "Anthropic", %w[low medium high xhigh max] ],
      "anthropic/claude-fable-5.1" => [ "Anthropic", %w[low medium high xhigh max] ],
      "anthropic/claude-haiku-5.5" => [ "Anthropic", %w[low medium high xhigh max] ],
      "x-ai/grok-4.7" => [ "xAI", %w[low medium high xhigh] ],
      "xiaomi/mimo-v2.6-pro" => [ "Xiaomi", %w[none high] ],
      "xiaomi/mimo-v2.6-pro-ultraspeed" => [ "Xiaomi", %w[none high] ],
      "xiaomi/mimo-v2.6-flash" => [ "Xiaomi", %w[none high] ],
      "meta/muse-wonder" => [ "Meta", %w[none high] ],
      "meta/muse-spark-open" => [ "Meta", %w[none high] ],
      "meta/muse-ember" => [ "Meta", %w[none high] ],
      "meta/muse-ember-1.1" => [ "Meta", %w[none high] ],
      "meta/muse-glimmer-1.5" => [ "Meta", %w[none high] ],
      "mistralai/mistral-5-flash" => [ "Mistral", %w[none high] ],
      "mistralai/mistral-5-nano" => [ "Mistral", %w[none high] ],
      "deepseek/deepseek-v4.1-flash-1017" => [ "DeepSeek", %w[none high] ],
      "deepseek/deepseek-v4.1-flash-1214" => [ "DeepSeek", %w[none high] ],
      "minimax/minimax-m4" => [ "MiniMax", %w[none high] ],
      "minimax/minimax-m3.1-flash" => [ "MiniMax", %w[none high] ],
      "inception/mercury-3" => [ "Inception", %w[none high] ],
      "prism-ml/ternary-bonsai-2-9b" => [ "Prism ML", %w[none high] ],
      "amazon/ergo-1.0" => [ "Amazon", %w[none high] ],
      "z-ai/glm-5.4" => [ "Z.ai", %w[none high] ],
      "qwen/qwen4-35b-a3b" => [ "Qwen", %w[none high] ],
      "moonshotai/kimi-k3.1-pro" => [ "Moonshot / Kimi", %w[none high] ],
      "moonshotai/kimi-k3.2-flash" => [ "Moonshot / Kimi", %w[low high max] ],
      "google/gemini-4-argon" => [ "Google", %w[low medium high] ],
      "google/gemini-4-carbon" => [ "Google", %w[low medium high] ]
    }.each do |id, (group, efforts)|
      assert Chat::MODELS.any? { |model| model[:model_id] == id && model[:group] == group }, id
      assert Chat.supports_thinking?(id), id
      assert_equal efforts, Chat.reasoning_effort_config(id)[:options].pluck(:value), id
    end
  end

  test "GPT-6.3 Astra, GPT-6.2 Sol and Gemini 3.8 are top picks and available in their provider groups" do
    {
      "openai/gpt-6.3-astra" => [ "GPT-6.3 Astra", "OpenAI", "gpt-6.3-astra" ],
      "openai/gpt-6.2-sol" => [ "GPT-6.2 Sol", "OpenAI", "gpt-6.2-sol" ],
      "google/gemini-3.8-flash" => [ "Gemini 3.8 Flash", "Google", "gemini-3.8-flash" ]
    }.each do |id, (label, group, provider_id)|
      entries = Chat::MODELS.select { |model| model[:model_id] == id }
      assert_equal [ "Top Models", group ], entries.pluck(:group)
      assert entries.all? { |model| model[:label] == label && model[:provider_model_id] == provider_id }
      assert Chat.supports_thinking?(id)
      assert_equal provider_id, Chat.provider_model_id(id)
    end
    assert_equal [ "OpenAI" ], Chat::MODELS.select { |model| model[:model_id] == "openai/gpt-6-astra" }.pluck(:group)
    assert_equal [ "OpenAI" ], Chat::MODELS.select { |model| model[:model_id] == "openai/gpt-6.2-astra" }.pluck(:group)
    assert Chat.model_config("openai/gpt-5.6-sol")
    assert Chat.model_config("google/gemini-3.7-flash")
    assert Chat.supports_audio_input?("google/gemini-3.8-flash")
  end

  test "Gemini 4 Hydrogen uses the Google group and its four thinking levels" do
    id = "google/gemini-4-hydrogen"
    entries = Chat::MODELS.select { |model| model[:model_id] == id }
    assert_equal [ "Google" ], entries.pluck(:group)
    assert_equal "Gemini 4 Hydrogen", entries.first[:label]
    assert_equal "gemini-4-hydrogen", Chat.provider_model_id(id)
    assert Chat.supports_thinking?(id)
    config = Chat.reasoning_effort_config(id)
    assert_equal "Thinking level", config[:label]
    assert_equal "high", config[:default]
    efforts = config[:options].pluck(:value)
    assert_equal %w[low medium high xhigh], efforts
    refute_includes efforts, "minimal"
    refute_includes efforts, "none"
    assert_equal efforts, Chat.reasoning_effort_config("google/gemini-4-neon")[:options].pluck(:value)
    assert_equal "high", Chat.reasoning_effort_config("google/gemini-4-neon")[:default]
    assert_equal "gemini-4-neon", Chat.provider_model_id("google/gemini-4-neon")
    assert_equal [ "Google" ], Chat::MODELS.select { |model| model[:model_id] == "google/gemini-4-neon" }.pluck(:group)
    %w[google/gemini-4-carbon google/gemini-4-argon].each do |sibling|
      assert_equal %w[low medium high], Chat.reasoning_effort_config(sibling)[:options].pluck(:value)
    end
  end

  test "Gemini Helium uses the Google group and five thinking levels including minimal" do
    id = "google/gemini-helium"
    entries = Chat::MODELS.select { |model| model[:model_id] == id }
    assert_equal [ "Google" ], entries.pluck(:group)
    assert_equal "Gemini Helium", entries.first[:label]
    assert_equal "gemini-helium", Chat.provider_model_id(id)
    assert Chat.supports_thinking?(id)
    config = Chat.reasoning_effort_config(id)
    assert_equal "Thinking level", config[:label]
    assert_equal "high", config[:default]
    assert_equal %w[minimal low medium high xhigh], config[:options].pluck(:value)
    refute_includes Chat.reasoning_effort_config("google/gemini-4-hydrogen")[:options].pluck(:value), "minimal"
  end

  test "Inkling 2 Small is an OpenRouter-only Thinking Machines model with thinking controls" do
    id = "thinkingmachines/inkling-2-small"
    entries = Chat::MODELS.select { |model| model[:model_id] == id }
    assert_equal [ "Thinking Machines" ], entries.pluck(:group)
    assert_equal "Inkling 2 Small", entries.first[:label]
    assert_nil entries.first[:provider_model_id]
    assert Chat.supports_thinking?(id)
    config = Chat.reasoning_effort_config(id)
    assert_equal "Thinking mode", config[:label]
    assert_equal "high", config[:default]
    assert_equal %w[none high], config[:options].pluck(:value)
  end

  test "new models expose their reasoning profiles" do
    astra = Chat.reasoning_effort_config("openai/gpt-6-astra")
    assert_equal "medium", astra[:default]
    assert_equal %w[low medium high xhigh max ultra], astra[:options].pluck(:value)
    gemini = Chat.reasoning_effort_config("google/gemini-3.8-flash")
    assert_equal "Thinking level", gemini[:label]
    assert_equal %w[minimal low medium high], gemini[:options].pluck(:value)
  end

  test "supports_thinking? returns true for capable models" do
    assert Chat.supports_thinking?("anthropic/claude-opus-4.5")
    assert Chat.supports_thinking?("anthropic/claude-sonnet-4.5")
    assert Chat.supports_thinking?("openai/gpt-5.2")
    assert Chat.supports_thinking?("openai/gpt-5.1")
    assert Chat.supports_thinking?("openai/gpt-5")
    assert Chat.supports_thinking?("google/gemini-3.1-pro-preview")
    assert Chat.supports_thinking?("x-ai/grok-4.3")
    assert Chat.supports_thinking?("x-ai/grok-4.20")
    assert Chat.supports_thinking?("x-ai/grok-4.20-multi-agent")
  end

  test "supports_thinking? returns false for non-capable models" do
    refute Chat.supports_thinking?("anthropic/claude-haiku-4.5")
    refute Chat.supports_thinking?("openai/gpt-4o")
    refute Chat.supports_thinking?("openai/gpt-4o-mini")
    refute Chat.supports_thinking?("openai/gpt-5-mini")
    refute Chat.supports_thinking?("openai/gpt-5-nano")
    refute Chat.supports_thinking?("google/gemini-2.5-pro")
  end

  test "supports_thinking? returns false for unknown models" do
    refute Chat.supports_thinking?("unknown/model")
    refute Chat.supports_thinking?("nonexistent/gpt-10")
    refute Chat.supports_thinking?(nil)
  end

  test "reasoning effort config exposes every Sol level from Chaos" do
    config = Chat.reasoning_effort_config("openai/gpt-5.6-sol")

    assert_equal "low", config[:default]
    assert_equal %w[low medium high xhigh max ultra], config[:options].pluck(:value)
    assert_equal "Ultra", config[:options].last[:label]
  end

  test "reasoning effort config uses Anthropic effort terminology for Fable" do
    config = Chat.reasoning_effort_config("anthropic/claude-fable-5")

    assert_equal "Effort", config[:label]
    assert_equal "high", config[:default]
    assert_equal %w[low medium high xhigh max ultra], config[:options].pluck(:value)
    assert_equal "Ultra", config[:options].last[:label]
  end

  test "reasoning effort config keeps other Anthropic models model-specific" do
    config = Chat.reasoning_effort_config("anthropic/claude-opus-5")

    assert_equal "Effort", config[:label]
    assert_equal %w[low medium high xhigh max], config[:options].pluck(:value)
  end

  test "reasoning effort config uses thinking levels for Gemini" do
    config = Chat.reasoning_effort_config("google/gemini-3.7-flash")

    assert_equal "Thinking level", config[:label]
    assert_equal %w[minimal low medium high], config[:options].pluck(:value)
  end

  test "reasoning effort config uses thinking mode for toggle providers" do
    config = Chat.reasoning_effort_config("qwen/qwen3.7-max")

    assert_equal "Thinking mode", config[:label]
    assert_equal %w[none high], config[:options].pluck(:value)
    assert_equal %w[Off On], config[:options].pluck(:label)
  end

  test "reasoning effort config is absent for models without a configurable setting" do
    assert_nil Chat.reasoning_effort_config("openai/gpt-4o")
  end

  test "requires_direct_api_for_thinking? returns true for Claude 4+ models" do
    assert Chat.requires_direct_api_for_thinking?("anthropic/claude-opus-4.5")
    assert Chat.requires_direct_api_for_thinking?("anthropic/claude-sonnet-4.5")
  end

  test "requires_direct_api_for_thinking? returns false for non-Claude 4 models" do
    refute Chat.requires_direct_api_for_thinking?("openai/gpt-5.2")
    refute Chat.requires_direct_api_for_thinking?("openai/gpt-5")
    refute Chat.requires_direct_api_for_thinking?("google/gemini-3.1-pro-preview")
  end

  test "requires_direct_api_for_thinking? returns false for unknown models" do
    refute Chat.requires_direct_api_for_thinking?("unknown/model")
    refute Chat.requires_direct_api_for_thinking?(nil)
  end

  test "provider_model_id returns correct Anthropic model ID for Claude 4.5 Opus" do
    assert_equal "claude-opus-4-5-20251101", Chat.provider_model_id("anthropic/claude-opus-4.5")
  end

  test "provider_model_id returns correct Anthropic model ID for Claude 4.5 Sonnet" do
    assert_equal "claude-sonnet-4-5-20250929", Chat.provider_model_id("anthropic/claude-sonnet-4.5")
  end

  test "provider_model_id falls back to stripping provider prefix for OpenAI models" do
    assert_equal "gpt-5.2", Chat.provider_model_id("openai/gpt-5.2")
    assert_equal "gpt-5", Chat.provider_model_id("openai/gpt-5")
    assert_equal "gpt-4o", Chat.provider_model_id("openai/gpt-4o")
  end

  test "provider_model_id falls back to stripping provider prefix for Google models" do
    assert_equal "gemini-3.1-pro-preview", Chat.provider_model_id("google/gemini-3.1-pro-preview")
    assert_equal "gemini-2.5-pro", Chat.provider_model_id("google/gemini-2.5-pro")
  end

  test "provider_model_id returns current direct xAI model IDs for Grok models" do
    assert_equal "grok-4.6", Chat.provider_model_id("x-ai/grok-4.6")
    assert_equal "grok-4.5", Chat.provider_model_id("x-ai/grok-4.5")
    assert_equal "grok-4.3", Chat.provider_model_id("x-ai/grok-4.3")
    assert_equal "grok-4.20-0309-reasoning", Chat.provider_model_id("x-ai/grok-4.20")
    assert_equal "grok-4.20-multi-agent-0309", Chat.provider_model_id("x-ai/grok-4.20-multi-agent")
  end

  test "provider_model_id handles models without provider prefix" do
    assert_equal "gpt-5", Chat.provider_model_id("gpt-5")
    assert_equal "claude-opus-4", Chat.provider_model_id("claude-opus-4")
  end

  test "model_config returns correct config for known models" do
    config = Chat.model_config("anthropic/claude-opus-4.5")
    assert_not_nil config
    assert_equal "anthropic/claude-opus-4.5", config[:model_id]
    assert_equal "Claude Opus 4.5", config[:label]
    assert_equal "Anthropic", config[:group]
    assert_equal true, config.dig(:thinking, :supported)
    assert_equal true, config.dig(:thinking, :requires_direct_api)
    assert_equal "claude-opus-4-5-20251101", config[:provider_model_id]
  end

  test "model_config returns correct config for models without thinking" do
    config = Chat.model_config("openai/gpt-4o")
    assert_not_nil config
    assert_equal "openai/gpt-4o", config[:model_id]
    assert_equal "GPT-4o", config[:label]
    assert_nil config.dig(:thinking, :supported)
  end

  test "model_config returns nil for unknown models" do
    assert_nil Chat.model_config("unknown/model")
    assert_nil Chat.model_config("fake/gpt-100")
    assert_nil Chat.model_config(nil)
  end

  test "MODELS constant uses stable Grok 4.20 entries instead of beta slugs" do
    model_ids = Chat::MODELS.map { |model| model[:model_id] }

    assert_includes model_ids, "x-ai/grok-4.20"
    assert_includes model_ids, "x-ai/grok-4.20-multi-agent"
    refute model_ids.any? { |model_id| model_id.include?("grok-4.20") && model_id.include?("beta") }
  end

  test "MODELS constant includes contemplative essayist probe OpenRouter models" do
    model_ids = Chat::MODELS.map { |model| model[:model_id] }

    [
      "anthropic/claude-sonnet-4.6",
      "deepseek/deepseek-chat",
      "google/gemini-2.5-flash-lite",
      "google/gemini-3.1-flash-lite",
      "google/gemini-3.5-flash",
      "google/gemma-4-26b-a4b-it",
      "google/gemma-4-31b-it",
      "minimax/minimax-m2",
      "minimax/minimax-m2.7",
      "moonshotai/kimi-k2-0905",
      "moonshotai/kimi-k2-thinking",
      "moonshotai/kimi-k2.5",
      "moonshotai/kimi-k2.6",
      "openai/gpt-4o-2024-08-06",
      "openai/gpt-5.1-codex",
      "openai/gpt-5.2-codex",
      "openai/gpt-5.3-codex",
      "qwen/qwen3-coder-flash",
      "qwen/qwen3.5-flash-02-23",
      "qwen/qwen3.5-plus-20260420",
      "qwen/qwen3.6-flash",
      "qwen/qwen3.6-plus",
      "qwen/qwen3.7-max",
      "z-ai/glm-4.5",
      "z-ai/glm-4.6",
      "z-ai/glm-4.7",
      "z-ai/glm-5.1"
    ].each do |model_id|
      assert_includes model_ids, model_id
    end
  end

  test "coding-plan aliases no route serves are not offered" do
    model_ids = Chat::MODELS.map { |model| model[:model_id] }

    %w[moonshotai/kimi-coding z-ai/glm-5.1-coding z-ai/glm-4.6-coding].each do |model_id|
      assert_not_includes model_ids, model_id
    end
  end

  test "Claude Opus 4.1 stays on OpenRouter because Anthropic retired its direct ID" do
    config = Chat.model_config("anthropic/claude-opus-4.1")

    assert_nil config[:provider_model_id]
    assert_equal({ provider: :openrouter, model_id: "anthropic/claude-opus-4.1" },
      ResolvesProvider.resolve_provider("anthropic/claude-opus-4.1"))
  end

  test "Top Models uses Grok 4.7 as the xAI recommendation" do
    top_xai_model = Chat::MODELS.find { |model| model[:group] == "Top Models" && model[:model_id].start_with?("x-ai/") }

    assert_equal "x-ai/grok-4.7", top_xai_model[:model_id]
    assert_equal "grok-4.7", top_xai_model[:provider_model_id]
  end

  # One latest flagship per lab, except OpenAI: the latest Astra and Sol both,
  # on Daniel's ask (souls.house YAqvNY eDbmBM, 2026-11-17).
  test "Top Models includes the latest flagship per lab" do
    top_model_ids = Chat::MODELS
      .select { |model| model[:group] == "Top Models" }
      .map { |model| model[:model_id] }

    assert_equal [
      "openai/gpt-6.3-astra",
      "openai/gpt-6.2-sol",
      "anthropic/claude-opus-5.6",
      "deepseek/deepseek-v4-pro-0813",
      "google/gemini-3.8-flash",
      "x-ai/grok-4.7",
      "mistralai/mistral-large-2512",
      "meta-llama/llama-4-maverick",
      "minimax/minimax-m3",
      "moonshotai/kimi-k3.1-pro",
      "qwen/qwen4-max",
      "xiaomi/mimo-v2.6-pro",
      "z-ai/glm-5.4"
    ], top_model_ids

    assert_equal "OpenAI", Chat.model_config("openai/gpt-5.5")[:group]
    assert_equal "Anthropic", Chat.model_config("anthropic/claude-opus-4.7")[:group]
    assert_equal "DeepSeek", Chat.model_config("deepseek/deepseek-v3.2")[:group]
  end

  test "MODELS constant includes the latest OpenRouter catalog additions" do
    model_ids = Chat::MODELS.map { |model| model[:model_id] }

    [
      "deepseek/deepseek-v4-flash-0731",
      "deepseek/deepseek-v4-pro-0813",
      "google/gemini-3.5-flash-lite",
      "google/gemini-3.6-flash",
      "google/gemini-3.7-flash",
      "moonshotai/kimi-k3",
      "qwen/qwen3.7-flash",
      "qwen/qwen3.8-2.4t-a95b",
      "qwen/qwen4-max",
      "qwen/qwen3.8-omni-flash",
      "qwen/qwen3.8-max-0902",
      "qwen/qwen3.8-max-prime",
      "qwen/qwen3.7-plus",
      "x-ai/grok-4.6",
      "z-ai/glm-5.3",
      "z-ai/glm-5.3-prime",
      "z-ai/glm-5.3-flashx-legal",
      "z-ai/glm-5.4"
    ].each do |model_id|
      assert_includes model_ids, model_id
    end
  end

  test "MODELS constant includes thinking metadata for all thinking-capable models" do
    thinking_models = Chat::MODELS.select { |m| m.dig(:thinking, :supported) == true }

    # Verify we have thinking models
    assert thinking_models.any?, "Should have at least one thinking-capable model"

    # Claude 4+ models with a direct route keep thinking on it. Opus 4.1 has
    # none left (Anthropic retired its ID) and thinks through OpenRouter.
    claude_4_models = thinking_models.select do |m|
      m[:model_id].match?(/claude-(opus|sonnet)-4/) && m[:model_id] != "anthropic/claude-opus-4.1"
    end
    claude_4_models.each do |model|
      assert_equal true, model.dig(:thinking, :requires_direct_api),
                   "#{model[:model_id]} should require direct API"
      assert model[:provider_model_id].present?,
                   "#{model[:model_id]} should have provider_model_id"
    end
  end

  test "MODELS constant includes Claude Opus 4.8 direct Anthropic mapping" do
    model = Chat::MODELS.find { |m| m[:model_id] == "anthropic/claude-opus-4.8" }

    assert model, "Claude Opus 4.8 should be available"
    assert_equal "Claude Opus 4.8", model[:label]
    assert_equal "Anthropic", model[:group]
    assert_equal "claude-opus-4-8", model[:provider_model_id]
    assert_equal true, model.dig(:thinking, :supported)
    assert_equal true, model.dig(:thinking, :requires_direct_api)
  end

  test "MODELS constant includes corpus-v2 models added after Claude Opus 4.8" do
    model_ids = Chat::MODELS.map { |model| model[:model_id] }

    [
      "anthropic/claude-fable-5",
      "anthropic/claude-sonnet-5",
      "meta-llama/llama-3.1-70b-instruct",
      "meta-llama/llama-3.1-8b-instruct",
      "meta-llama/llama-3.2-1b-instruct",
      "meta-llama/llama-3.2-3b-instruct",
      "meta-llama/llama-3.3-70b-instruct",
      "meta-llama/llama-4-maverick",
      "meta-llama/llama-4-scout",
      "minimax/minimax-m3",
      "mistralai/codestral-2508",
      "mistralai/devstral-2512",
      "mistralai/ministral-14b-2512",
      "mistralai/ministral-3b-2512",
      "mistralai/ministral-8b-2512",
      "mistralai/mistral-large-2512",
      "mistralai/mistral-medium-3",
      "mistralai/mistral-medium-3.1",
      "mistralai/mistral-medium-3-5",
      "mistralai/mistral-nemo",
      "mistralai/mistral-saba",
      "mistralai/mistral-small-24b-instruct-2501",
      "mistralai/mistral-small-2603",
      "mistralai/mistral-small-3.1-24b-instruct",
      "mistralai/mistral-small-3.2-24b-instruct",
      "mistralai/mixtral-8x22b-instruct",
      "moonshotai/kimi-k2.7-code",
      "openai/gpt-4",
      "openai/gpt-4-turbo",
      "openai/gpt-4.1-nano",
      "openai/gpt-4.1-mini",
      "openai/gpt-4o-mini",
      "openai/gpt-5.1-codex-max",
      "openai/gpt-5.1-codex-mini",
      "openai/gpt-5.4-mini",
      "openai/gpt-5.4-nano",
      "openai/gpt-5.6-luna",
      "openai/gpt-5.6-sol",
      "openai/gpt-5.6-terra",
      "openai/gpt-5-mini",
      "openai/gpt-5-nano",
      "openai/gpt-oss-120b",
      "openai/gpt-oss-20b",
      "x-ai/grok-4.20",
      "x-ai/grok-4.20-non-reasoning",
      "x-ai/grok-build-0.1",
      "z-ai/glm-5.2"
    ].each do |model_id|
      assert_includes model_ids, model_id
    end
  end

  test "new direct corpus-v2 models use their verified provider model IDs" do
    assert_equal "claude-sonnet-5", Chat.provider_model_id("anthropic/claude-sonnet-5")
    assert_equal "claude-fable-5", Chat.provider_model_id("anthropic/claude-fable-5")
    %w[
      gpt-5.1-codex-max
      gpt-5.1-codex-mini
      gpt-5.4-mini
      gpt-5.4-nano
      gpt-5.6-sol
      gpt-5.6-terra
      gpt-5.6-luna
    ].each do |model_id|
      assert_equal model_id, Chat.provider_model_id("openai/#{model_id}")
    end
    assert_equal "grok-4.20-0309-reasoning", Chat.provider_model_id("x-ai/grok-4.20")
    assert_equal "grok-4.20-0309-non-reasoning", Chat.provider_model_id("x-ai/grok-4.20-non-reasoning")
    assert_equal "grok-build-0.1", Chat.provider_model_id("x-ai/grok-build-0.1")
  end

  test "MODELS constant does not include thinking metadata for non-capable models" do
    non_thinking_models = Chat::MODELS.reject { |m| m.dig(:thinking, :supported) == true }

    # Verify we have non-thinking models
    assert non_thinking_models.any?, "Should have models without thinking"

    # Verify none have requires_direct_api flag
    non_thinking_models.each do |model|
      refute_equal true, model.dig(:thinking, :requires_direct_api),
                   "#{model[:model_id]} should not require direct API"
    end
  end

end
