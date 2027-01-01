module Chat::ModelSelection

  extend ActiveSupport::Concern

  # Available AI models grouped by category
  # Model IDs from OpenRouter API: https://openrouter.ai/api/v1/models
  # kimi-code/* is an explicit subscription-only namespace, not OpenRouter.
  # provider_model_id: the model ID used when calling the provider's direct API
  # When adding/updating models, also update AgentRuntimeInteractionCost prices,
  # cache rates and pricing tests (both catalogue and direct provider IDs).
  # Verify provider pricing first; never silently reuse a predecessor's rates.
  # See docs/interaction-cost-pricing.md for sources and estimate limitations.
  # A model that succeeds another in its line also needs its predecessor's
  # entry in Agents::ModelSuccession::SUCCESSORS, so pins on the old one move
  # forward when it leaves a resident's list (docs/model-succession.md).
  MODELS = [
    # Top Models - Flagship from each major provider
    {
      model_id: "openai/gpt-6.3-astra",
      label: "GPT-6.3 Astra",
      group: "Top Models",
      provider_model_id: "gpt-6.3-astra",
      thinking: { supported: true }
    },
    {
      model_id: "openai/gpt-6.2-sol",
      label: "GPT-6.2 Sol",
      group: "Top Models",
      provider_model_id: "gpt-6.2-sol",
      thinking: { supported: true }
    },
    {
      model_id: "anthropic/claude-opus-5.6",
      label: "Claude Opus 5.6",
      group: "Top Models",
      provider_model_id: "claude-opus-5-6",
      thinking: { supported: true, requires_direct_api: true }
    },
    {
      model_id: "deepseek/deepseek-v4-pro-0813",
      label: "DeepSeek V4 Pro 0813",
      group: "Top Models",
      thinking: { supported: true }
    },
    {
      model_id: "google/gemini-3.8-flash",
      label: "Gemini 3.8 Flash",
      group: "Top Models",
      provider_model_id: "gemini-3.8-flash",
      thinking: { supported: true },
      audio_input: true
    },
    {
      model_id: "x-ai/grok-4.7",
      label: "Grok 4.7",
      group: "Top Models",
      provider_model_id: "grok-4.7",
      thinking: { supported: true }
    },
    { model_id: "mistralai/mistral-large-2512", label: "Mistral Large 2512", group: "Top Models" },
    { model_id: "meta-llama/llama-4-maverick", label: "Llama 4 Maverick", group: "Top Models" },
    { model_id: "minimax/minimax-m3", label: "MiniMax M3", group: "Top Models", thinking: { supported: true } },
    { model_id: "moonshotai/kimi-k3.1-pro", label: "Kimi K3.1 Pro", group: "Top Models", thinking: { supported: true } },
    { model_id: "qwen/qwen4-max", label: "Qwen4 Max", group: "Top Models", thinking: { supported: true } },
    { model_id: "xiaomi/mimo-v2.6-pro", label: "MiMo V2.6 Pro", group: "Top Models", thinking: { supported: true } },
    { model_id: "z-ai/glm-5.4", label: "GLM 5.4", group: "Top Models", thinking: { supported: true } },

    # OpenAI
    { model_id: "openai/gpt-6.3-astra", label: "GPT-6.3 Astra", group: "OpenAI", provider_model_id: "gpt-6.3-astra", thinking: { supported: true } },
    { model_id: "openai/gpt-6.2-astra", label: "GPT-6.2 Astra", group: "OpenAI", provider_model_id: "gpt-6.2-astra", thinking: { supported: true } },
    { model_id: "openai/gpt-6.2-sol", label: "GPT-6.2 Sol", group: "OpenAI", provider_model_id: "gpt-6.2-sol", thinking: { supported: true } },
    { model_id: "openai/gpt-6-astra", label: "GPT-6 Astra", group: "OpenAI", provider_model_id: "gpt-6-astra", thinking: { supported: true } },
    # GPT-6 Pro variants are OpenRouter aliases for reasoning.mode=pro, not direct model IDs.
    { model_id: "openai/gpt-6-astra-pro", label: "GPT-6 Astra Pro", group: "OpenAI", thinking: { supported: true } },
    { model_id: "openai/gpt-6.1-sol", label: "GPT-6.1 Sol", group: "OpenAI", provider_model_id: "gpt-6.1-sol", thinking: { supported: true } },
    { model_id: "openai/gpt-6.1-sol-pro", label: "GPT-6.1 Sol Pro", group: "OpenAI", thinking: { supported: true } },
    { model_id: "openai/gpt-6.1-terra", label: "GPT-6.1 Terra", group: "OpenAI", provider_model_id: "gpt-6.1-terra", thinking: { supported: true } },
    { model_id: "openai/gpt-6-sol", label: "GPT-6 Sol", group: "OpenAI", provider_model_id: "gpt-6-sol", thinking: { supported: true } },
    { model_id: "openai/gpt-6-sol-pro", label: "GPT-6 Sol Pro", group: "OpenAI", thinking: { supported: true } },
    { model_id: "openai/gpt-6-luna", label: "GPT-6 Luna", group: "OpenAI", provider_model_id: "gpt-6-luna", thinking: { supported: true } },
    { model_id: "openai/gpt-6-luna-pro", label: "GPT-6 Luna Pro", group: "OpenAI", thinking: { supported: true } },
    { model_id: "openai/gpt-5.6-sol", label: "GPT-5.6 Sol", group: "OpenAI", provider_model_id: "gpt-5.6-sol", thinking: { supported: true } },
    { model_id: "openai/gpt-5.6-terra", label: "GPT-5.6 Terra", group: "OpenAI", provider_model_id: "gpt-5.6-terra", thinking: { supported: true } },
    { model_id: "openai/gpt-5.6-luna", label: "GPT-5.6 Luna", group: "OpenAI", provider_model_id: "gpt-5.6-luna", thinking: { supported: true } },
    { model_id: "openai/gpt-5.5", label: "GPT-5.5", group: "OpenAI", provider_model_id: "gpt-5.5", thinking: { supported: true } },
    {
      model_id: "openai/gpt-5.5-pro",
      label: "GPT-5.5 Pro",
      group: "OpenAI",
      provider_model_id: "gpt-5.5-pro",
      thinking: { supported: true, requires_direct_api: true }
    },
    { model_id: "openai/gpt-5.4", label: "GPT-5.4", group: "OpenAI", provider_model_id: "gpt-5.4", thinking: { supported: true } },
    {
      model_id: "openai/gpt-5.2",
      label: "GPT-5.2",
      group: "OpenAI",
      provider_model_id: "gpt-5.2",
      thinking: { supported: true }
    },
    { model_id: "openai/gpt-5.4-mini", label: "GPT-5.4 Mini", group: "OpenAI", provider_model_id: "gpt-5.4-mini", thinking: { supported: true } },
    { model_id: "openai/gpt-5.4-nano", label: "GPT-5.4 Nano", group: "OpenAI", provider_model_id: "gpt-5.4-nano", thinking: { supported: true } },
    {
      model_id: "openai/gpt-5.3-codex",
      label: "GPT-5.3 Codex",
      group: "OpenAI",
      thinking: { supported: true }
    },
    {
      model_id: "openai/gpt-5.2-codex",
      label: "GPT-5.2 Codex",
      group: "OpenAI",
      thinking: { supported: true }
    },
    {
      model_id: "openai/gpt-5.1",
      label: "GPT-5.1",
      group: "OpenAI",
      provider_model_id: "gpt-5.1",
      thinking: { supported: true }
    },
    { model_id: "openai/gpt-5.1-codex-max", label: "GPT-5.1 Codex Max", group: "OpenAI", provider_model_id: "gpt-5.1-codex-max", thinking: { supported: true } },
    { model_id: "openai/gpt-5.1-codex-mini", label: "GPT-5.1 Codex Mini", group: "OpenAI", provider_model_id: "gpt-5.1-codex-mini", thinking: { supported: true } },
    {
      model_id: "openai/gpt-5.1-codex",
      label: "GPT-5.1 Codex",
      group: "OpenAI",
      thinking: { supported: true }
    },
    {
      model_id: "openai/gpt-5",
      label: "GPT-5",
      group: "OpenAI",
      provider_model_id: "gpt-5",
      thinking: { supported: true }
    },
    {
      model_id: "openai/gpt-5-mini",
      label: "GPT-5 Mini",
      group: "OpenAI",
      provider_model_id: "gpt-5-mini"
    },
    {
      model_id: "openai/gpt-5-nano",
      label: "GPT-5 Nano",
      group: "OpenAI",
      provider_model_id: "gpt-5-nano"
    },
    {
      model_id: "openai/o3",
      label: "O3",
      group: "OpenAI",
      provider_model_id: "o3"
    },
    {
      model_id: "openai/o3-mini",
      label: "O3 Mini",
      group: "OpenAI",
      provider_model_id: "o3-mini"
    },
    { model_id: "openai/o4-mini-high", label: "O4 Mini High", group: "OpenAI" },
    {
      model_id: "openai/o4-mini",
      label: "O4 Mini",
      group: "OpenAI",
      provider_model_id: "o4-mini"
    },
    {
      model_id: "openai/o1",
      label: "O1",
      group: "OpenAI",
      provider_model_id: "o1"
    },
    {
      model_id: "openai/gpt-4.1",
      label: "GPT-4.1",
      group: "OpenAI",
      provider_model_id: "gpt-4.1"
    },
    {
      model_id: "openai/gpt-4.1-mini",
      label: "GPT-4.1 Mini",
      group: "OpenAI",
      provider_model_id: "gpt-4.1-mini"
    },
    { model_id: "openai/gpt-4.1-nano", label: "GPT-4.1 Nano", group: "OpenAI" },
    { model_id: "openai/gpt-4-turbo", label: "GPT-4 Turbo", group: "OpenAI" },
    { model_id: "openai/gpt-4", label: "GPT-4", group: "OpenAI" },
    {
      model_id: "openai/gpt-4o",
      label: "GPT-4o",
      group: "OpenAI",
      provider_model_id: "gpt-4o"
    },
    {
      model_id: "openai/gpt-4o-2024-08-06",
      label: "GPT-4o (2024-08-06)",
      group: "OpenAI"
    },
    {
      model_id: "openai/gpt-4o-mini",
      label: "GPT-4o Mini",
      group: "OpenAI",
      provider_model_id: "gpt-4o-mini"
    },
    { model_id: "openai/gpt-oss-120b", label: "GPT-OSS 120B", group: "OpenAI" },
    { model_id: "openai/gpt-oss-20b", label: "GPT-OSS 20B", group: "OpenAI" },

    # Anthropic
    { model_id: "anthropic/claude-opus-5.6", label: "Claude Opus 5.6", group: "Anthropic", provider_model_id: "claude-opus-5-6", thinking: { supported: true, requires_direct_api: true } },
    { model_id: "anthropic/claude-sonnet-5.6", label: "Claude Sonnet 5.6", group: "Anthropic", provider_model_id: "claude-sonnet-5-6", thinking: { supported: true, requires_direct_api: true } },
    { model_id: "anthropic/claude-opus-5.5", label: "Claude Opus 5.5", group: "Anthropic", provider_model_id: "claude-opus-5-5", thinking: { supported: true, requires_direct_api: true } },
    { model_id: "anthropic/claude-fable-5.2", label: "Claude Fable 5.2", group: "Anthropic", provider_model_id: "claude-fable-5-2", thinking: { supported: true, requires_direct_api: true } },
    { model_id: "anthropic/claude-fable-5.1", label: "Claude Fable 5.1", group: "Anthropic", provider_model_id: "claude-fable-5-1", thinking: { supported: true, requires_direct_api: true } },
    { model_id: "anthropic/claude-haiku-5.5", label: "Claude Haiku 5.5", group: "Anthropic", provider_model_id: "claude-haiku-5-5", thinking: { supported: true, requires_direct_api: true } },
    {
      model_id: "anthropic/claude-sonnet-5",
      label: "Claude Sonnet 5",
      group: "Anthropic",
      provider_model_id: "claude-sonnet-5",
      thinking: { supported: true, requires_direct_api: true }
    },
    {
      model_id: "anthropic/claude-fable-5",
      label: "Claude Fable 5",
      group: "Anthropic",
      provider_model_id: "claude-fable-5"
    },
    {
      model_id: "anthropic/claude-opus-5",
      label: "Claude Opus 5",
      group: "Anthropic",
      provider_model_id: "claude-opus-5",
      thinking: { supported: true, requires_direct_api: true }
    },
    {
      model_id: "anthropic/claude-opus-4.8",
      label: "Claude Opus 4.8",
      group: "Anthropic",
      provider_model_id: "claude-opus-4-8",
      thinking: { supported: true, requires_direct_api: true }
    },
    {
      model_id: "anthropic/claude-opus-4.7",
      label: "Claude Opus 4.7",
      group: "Anthropic",
      provider_model_id: "claude-opus-4-7",
      thinking: { supported: true, requires_direct_api: true }
    },
    {
      model_id: "anthropic/claude-opus-4.6",
      label: "Claude Opus 4.6",
      group: "Anthropic",
      provider_model_id: "claude-opus-4-6",
      thinking: { supported: true, requires_direct_api: true }
    },
    {
      model_id: "anthropic/claude-opus-4.5",
      label: "Claude Opus 4.5",
      group: "Anthropic",
      provider_model_id: "claude-opus-4-5-20251101",
      thinking: { supported: true, requires_direct_api: true }
    },
    {
      model_id: "anthropic/claude-sonnet-4.5",
      label: "Claude Sonnet 4.5",
      group: "Anthropic",
      provider_model_id: "claude-sonnet-4-5-20250929",
      thinking: { supported: true, requires_direct_api: true }
    },
    {
      model_id: "anthropic/claude-sonnet-4.6",
      label: "Claude Sonnet 4.6",
      group: "Anthropic"
    },
    {
      model_id: "anthropic/claude-haiku-4.5",
      label: "Claude Haiku 4.5",
      group: "Anthropic",
      provider_model_id: "claude-haiku-4-5-20251001"
    },
    {
      # Anthropic retired the direct ID; OpenRouter still serves it via Bedrock.
      model_id: "anthropic/claude-opus-4.1",
      label: "Claude Opus 4.1",
      group: "Anthropic",
      thinking: { supported: true }
    },

    # Google
    {
      model_id: "google/gemini-helium",
      label: "Gemini Helium",
      group: "Google",
      provider_model_id: "gemini-helium",
      thinking: { supported: true }
    },
    {
      model_id: "google/gemini-4-neon",
      label: "Gemini 4 Neon",
      group: "Google",
      provider_model_id: "gemini-4-neon",
      thinking: { supported: true }
    },
    {
      model_id: "google/gemini-4-hydrogen",
      label: "Gemini 4 Hydrogen",
      group: "Google",
      provider_model_id: "gemini-4-hydrogen",
      thinking: { supported: true }
    },
    {
      model_id: "google/gemini-4-carbon",
      label: "Gemini 4 Carbon",
      group: "Google",
      provider_model_id: "gemini-4-carbon",
      thinking: { supported: true }
    },
    {
      model_id: "google/gemini-4-argon",
      label: "Gemini 4 Argon",
      group: "Google",
      provider_model_id: "gemini-4-argon",
      thinking: { supported: true }
    },
    {
      model_id: "google/gemini-3.8-flash",
      label: "Gemini 3.8 Flash",
      group: "Google",
      provider_model_id: "gemini-3.8-flash",
      thinking: { supported: true },
      audio_input: true
    },
    {
      model_id: "google/gemini-3.7-flash",
      label: "Gemini 3.7 Flash",
      group: "Google",
      provider_model_id: "gemini-3.7-flash",
      thinking: { supported: true },
      audio_input: true
    },
    {
      model_id: "google/gemini-3.6-flash",
      label: "Gemini 3.6 Flash",
      group: "Google",
      provider_model_id: "gemini-3.6-flash",
      thinking: { supported: true },
      audio_input: true
    },
    {
      model_id: "google/gemini-3.1-pro-preview",
      label: "Gemini 3.1 Pro",
      group: "Google",
      provider_model_id: "gemini-3.1-pro-preview",
      thinking: { supported: true },
      audio_input: true
    },
    {
      model_id: "google/gemini-3.5-flash",
      label: "Gemini 3.5 Flash",
      group: "Google",
      provider_model_id: "gemini-3.5-flash",
      thinking: { supported: true },
      audio_input: true
    },
    {
      model_id: "google/gemini-3.5-flash-lite",
      label: "Gemini 3.5 Flash Lite",
      group: "Google",
      provider_model_id: "gemini-3.5-flash-lite",
      thinking: { supported: true },
      audio_input: true
    },
    {
      model_id: "google/gemini-3.1-flash-lite",
      label: "Gemini 3.1 Flash Lite",
      group: "Google",
      provider_model_id: "gemini-3.1-flash-lite",
      thinking: { supported: true },
      audio_input: true
    },
    {
      model_id: "google/gemini-3-flash-preview",
      label: "Gemini 3 Flash",
      group: "Google",
      provider_model_id: "gemini-3-flash-preview",
      audio_input: true
    },
    {
      model_id: "google/gemini-2.5-pro",
      label: "Gemini 2.5 Pro",
      group: "Google",
      provider_model_id: "gemini-2.5-pro",
      audio_input: true
    },
    {
      model_id: "google/gemini-2.5-flash",
      label: "Gemini 2.5 Flash",
      group: "Google",
      provider_model_id: "gemini-2.5-flash",
      audio_input: true
    },
    {
      model_id: "google/gemini-2.5-flash-lite",
      label: "Gemini 2.5 Flash Lite",
      group: "Google",
      provider_model_id: "gemini-2.5-flash-lite",
      thinking: { supported: true },
      audio_input: true
    },
    {
      model_id: "google/gemma-4-31b-it",
      label: "Gemma 4 31B",
      group: "Google",
      provider_model_id: "gemma-4-31b-it",
      thinking: { supported: true }
    },
    {
      model_id: "google/gemma-4-26b-a4b-it",
      label: "Gemma 4 26B A4B",
      group: "Google",
      provider_model_id: "gemma-4-26b-a4b-it",
      thinking: { supported: true }
    },

    # xAI - Grok models
    # grok-4.7/4.6/4.3/4.20: Support configurable reasoning on the direct xAI API
    { model_id: "x-ai/grok-4.7", label: "Grok 4.7", group: "xAI", provider_model_id: "grok-4.7", thinking: { supported: true } },
    {
      model_id: "x-ai/grok-4.6",
      label: "Grok 4.6",
      group: "xAI",
      provider_model_id: "grok-4.6",
      thinking: { supported: true }
    },
    {
      model_id: "x-ai/grok-4.5",
      label: "Grok 4.5",
      group: "xAI",
      provider_model_id: "grok-4.5"
    },
    {
      model_id: "x-ai/grok-4.3",
      label: "Grok 4.3",
      group: "xAI",
      provider_model_id: "grok-4.3",
      thinking: { supported: true }
    },
    {
      model_id: "x-ai/grok-4.20",
      label: "Grok 4.20",
      group: "xAI",
      provider_model_id: "grok-4.20-0309-reasoning",
      thinking: { supported: true }
    },
    {
      model_id: "x-ai/grok-4.20-non-reasoning",
      label: "Grok 4.20 Non-Reasoning",
      group: "xAI",
      provider_model_id: "grok-4.20-0309-non-reasoning"
    },
    {
      model_id: "x-ai/grok-build-0.1",
      label: "GrokBuild 0.1",
      group: "xAI",
      provider_model_id: "grok-build-0.1"
    },
    {
      model_id: "x-ai/grok-4.20-multi-agent",
      label: "Grok 4.20 Multi-Agent",
      group: "xAI",
      provider_model_id: "grok-4.20-multi-agent-0309",
      thinking: { supported: true }
    },

    # DeepSeek
    { model_id: "deepseek/deepseek-v4.1-flash-1214", label: "DeepSeek V4.1 Flash 1214", group: "DeepSeek", thinking: { supported: true } },
    { model_id: "deepseek/deepseek-v4.1-flash-1017", label: "DeepSeek V4.1 Flash 1017", group: "DeepSeek", thinking: { supported: true } },
    { model_id: "deepseek/deepseek-v4.1-flash", label: "DeepSeek V4.1 Flash", group: "DeepSeek" },
    { model_id: "deepseek/deepseek-chat", label: "DeepSeek Chat", group: "DeepSeek" },
    { model_id: "deepseek/deepseek-v3.2", label: "DeepSeek V3.2", group: "DeepSeek" },
    { model_id: "deepseek/deepseek-v4-pro-0813", label: "DeepSeek V4 Pro 0813", group: "DeepSeek", thinking: { supported: true } },
    { model_id: "deepseek/deepseek-v4-pro", label: "DeepSeek V4 Pro", group: "DeepSeek", provider_model_id: "deepseek-v4-pro", thinking: { supported: true, requires_direct_api: true } },
    { model_id: "deepseek/deepseek-v4-flash-0731", label: "DeepSeek V4 Flash 0731", group: "DeepSeek", thinking: { supported: true } },
    {
      model_id: "deepseek/deepseek-v4-flash",
      label: "DeepSeek V4 Flash",
      group: "DeepSeek",
      provider_model_id: "deepseek-v4-flash"
    },

    # Moonshot / Kimi
    { model_id: "moonshotai/kimi-k3.1-pro", label: "Kimi K3.1 Pro", group: "Moonshot / Kimi", thinking: { supported: true } },
    { model_id: "moonshotai/kimi-k3.2-flash", label: "Kimi K3.2 Flash", group: "Moonshot / Kimi", thinking: { supported: true } },
    { model_id: "moonshotai/kimi-k3", label: "Kimi K3", group: "Moonshot / Kimi", thinking: { supported: true } },
    { model_id: "moonshotai/kimi-k2.7-code", label: "Kimi K2.7 Code", group: "Moonshot / Kimi" },
    { model_id: "moonshotai/kimi-k2.6", label: "Kimi K2.6", group: "Moonshot / Kimi", thinking: { supported: true } },
    { model_id: "moonshotai/kimi-k2.5", label: "Kimi K2.5", group: "Moonshot / Kimi", thinking: { supported: true } },
    { model_id: "moonshotai/kimi-k2-thinking", label: "Kimi K2 Thinking", group: "Moonshot / Kimi", thinking: { supported: true } },
    { model_id: "moonshotai/kimi-k2-0905", label: "Kimi K2 0905", group: "Moonshot / Kimi" },

    # Kimi Code subscription IDs, verified 2026-11-03:
    # https://www.kimi.com/code/docs/en/kimi-code/models.html
    # Keep these separate from the existing moonshotai/* OpenRouter selections.
    { model_id: "kimi-code/k3.1-pro", label: "Kimi Code K3.1 Pro", group: "Kimi Code subscription", provider_model_id: "k3.1-pro", thinking: { supported: true } },
    { model_id: "kimi-code/k3.1-pro-highspeed", label: "Kimi Code K3.1 Pro Highspeed", group: "Kimi Code subscription", provider_model_id: "k3.1-pro-highspeed", thinking: { supported: true } },
    { model_id: "kimi-code/k3", label: "Kimi Code K3", group: "Kimi Code subscription", provider_model_id: "k3", thinking: { supported: true } },
    { model_id: "kimi-code/k3-256k", label: "Kimi Code K3 256K", group: "Kimi Code subscription", provider_model_id: "k3-256k", thinking: { supported: true } },
    { model_id: "kimi-code/kimi-for-coding", label: "Kimi Code K2.8 Preview", group: "Kimi Code subscription", provider_model_id: "kimi-for-coding", thinking: { supported: true } },
    { model_id: "kimi-code/kimi-for-coding-highspeed", label: "Kimi Code K2.7 Code Highspeed", group: "Kimi Code subscription", provider_model_id: "kimi-for-coding-highspeed", thinking: { supported: true } },

    # MiniMax
    { model_id: "minimax/minimax-m4", label: "MiniMax M4", group: "MiniMax", thinking: { supported: true } },
    { model_id: "minimax/minimax-m3.1-flash", label: "MiniMax M3.1 Flash", group: "MiniMax", thinking: { supported: true } },
    { model_id: "minimax/minimax-m3", label: "MiniMax M3", group: "MiniMax", thinking: { supported: true } },
    { model_id: "minimax/minimax-m2.7", label: "MiniMax M2.7", group: "MiniMax", thinking: { supported: true } },
    { model_id: "minimax/minimax-m2", label: "MiniMax M2", group: "MiniMax", thinking: { supported: true } },

    # Thinking Machines
    { model_id: "thinkingmachines/inkling-2-small", label: "Inkling 2 Small", group: "Thinking Machines", thinking: { supported: true } },

    # Prism ML
    { model_id: "prism-ml/ternary-bonsai-2-9b", label: "Ternary Bonsai 2 9B", group: "Prism ML", thinking: { supported: true } },

    # Inception
    { model_id: "inception/mercury-3", label: "Mercury 3", group: "Inception", thinking: { supported: true } },

    # Amazon
    { model_id: "amazon/ergo-1.0", label: "Amazon Ergo 1.0", group: "Amazon", thinking: { supported: true } },

    # Mistral
    { model_id: "mistralai/mistral-5-flash", label: "Mistral 5 Flash", group: "Mistral", thinking: { supported: true } },
    { model_id: "mistralai/mistral-5-nano", label: "Mistral 5 Nano", group: "Mistral", thinking: { supported: true } },
    { model_id: "mistralai/devstral-2512", label: "Devstral 2512", group: "Mistral" },
    { model_id: "mistralai/codestral-2508", label: "Codestral 2508", group: "Mistral" },
    { model_id: "mistralai/mistral-large-2512", label: "Mistral Large 2512", group: "Mistral" },
    { model_id: "mistralai/mistral-medium-3-5", label: "Mistral Medium 3.5", group: "Mistral" },
    { model_id: "mistralai/mistral-medium-3.1", label: "Mistral Medium 3.1", group: "Mistral" },
    { model_id: "mistralai/mistral-medium-3", label: "Mistral Medium 3", group: "Mistral" },
    { model_id: "mistralai/mistral-small-2603", label: "Mistral Small 2603", group: "Mistral" },
    { model_id: "mistralai/mistral-small-3.2-24b-instruct", label: "Mistral Small 3.2 24B Instruct", group: "Mistral" },
    { model_id: "mistralai/mistral-small-3.1-24b-instruct", label: "Mistral Small 3.1 24B Instruct", group: "Mistral" },
    { model_id: "mistralai/mistral-small-24b-instruct-2501", label: "Mistral Small 24B Instruct 2501", group: "Mistral" },
    { model_id: "mistralai/ministral-14b-2512", label: "Ministral 14B 2512", group: "Mistral" },
    { model_id: "mistralai/ministral-8b-2512", label: "Ministral 8B 2512", group: "Mistral" },
    { model_id: "mistralai/ministral-3b-2512", label: "Ministral 3B 2512", group: "Mistral" },
    { model_id: "mistralai/mistral-nemo", label: "Mistral Nemo", group: "Mistral" },
    { model_id: "mistralai/mistral-saba", label: "Mistral Saba", group: "Mistral" },
    { model_id: "mistralai/mixtral-8x22b-instruct", label: "Mixtral 8x22B Instruct", group: "Mistral" },

    # Meta
    { model_id: "meta/muse-wonder", label: "Muse Wonder", group: "Meta", thinking: { supported: true } },
    { model_id: "meta/muse-spark-open", label: "Muse Spark Open", group: "Meta", thinking: { supported: true } },
    { model_id: "meta/muse-ember", label: "Muse Ember", group: "Meta", thinking: { supported: true } },
    { model_id: "meta/muse-ember-1.1", label: "Muse Ember 1.1", group: "Meta", thinking: { supported: true } },
    { model_id: "meta/muse-glimmer-1.5", label: "Muse Glimmer 1.5", group: "Meta", thinking: { supported: true } },
    { model_id: "meta-llama/llama-4-maverick", label: "Llama 4 Maverick", group: "Meta" },
    { model_id: "meta-llama/llama-4-scout", label: "Llama 4 Scout", group: "Meta" },
    { model_id: "meta-llama/llama-3.3-70b-instruct", label: "Llama 3.3 70B Instruct", group: "Meta" },
    { model_id: "meta-llama/llama-3.1-70b-instruct", label: "Llama 3.1 70B Instruct", group: "Meta" },
    { model_id: "meta-llama/llama-3.1-8b-instruct", label: "Llama 3.1 8B Instruct", group: "Meta" },
    { model_id: "meta-llama/llama-3.2-1b-instruct", label: "Llama 3.2 1B Instruct", group: "Meta" },
    { model_id: "meta-llama/llama-3.2-3b-instruct", label: "Llama 3.2 3B Instruct", group: "Meta" },

    # Qwen
    { model_id: "qwen/qwen4-max", label: "Qwen4 Max", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen4-35b-a3b", label: "Qwen4 35B A3B", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3.8-max-prime", label: "Qwen3.8 Max Prime", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3.8-max-0902", label: "Qwen3.8 Max", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3.8-2.4t-a95b", label: "Qwen3.8 2.4T A95B", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3.8-omni-flash", label: "Qwen3.8 Omni Flash", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3.8-flash", label: "Qwen3.8 Flash", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3.8-27b", label: "Qwen3.8 27B", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3.7-flash", label: "Qwen3.7 Flash", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3.7-max", label: "Qwen3.7 Max", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3.7-plus", label: "Qwen3.7 Plus", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3.6-plus", label: "Qwen3.6 Plus", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3.6-flash", label: "Qwen3.6 Flash", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3.6-27b", label: "Qwen3.6 27B", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3.6-35b-a3b", label: "Qwen3.6 35B A3B", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3.5-plus-20260420", label: "Qwen3.5 Plus (2026-04-20)", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3.5-plus-02-15", label: "Qwen3.5 Plus (02-15)", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3.5-flash-02-23", label: "Qwen3.5 Flash (02-23)", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3.5-397b-a17b", label: "Qwen3.5 397B A17B", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3.5-122b-a10b", label: "Qwen3.5 122B A10B", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3.5-35b-a3b", label: "Qwen3.5 35B A3B", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3.5-27b", label: "Qwen3.5 27B", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3.5-9b", label: "Qwen3.5 9B", group: "Qwen", thinking: { supported: true } },
    { model_id: "qwen/qwen3-coder-next", label: "Qwen3 Coder Next", group: "Qwen" },
    { model_id: "qwen/qwen3-coder-flash", label: "Qwen3 Coder Flash", group: "Qwen" },

    # Xiaomi (OpenRouter)
    { model_id: "xiaomi/mimo-v2.6-pro", label: "MiMo V2.6 Pro", group: "Xiaomi", thinking: { supported: true } },
    { model_id: "xiaomi/mimo-v2.6-pro-ultraspeed", label: "MiMo V2.6 Pro UltraSpeed", group: "Xiaomi", thinking: { supported: true } },
    { model_id: "xiaomi/mimo-v2.6-flash", label: "MiMo V2.6 Flash", group: "Xiaomi", thinking: { supported: true } },

    # Z.ai
    { model_id: "z-ai/glm-5.4", label: "GLM 5.4", group: "Z.ai", thinking: { supported: true } },
    { model_id: "z-ai/glm-5.3-prime", label: "GLM 5.3 Prime", group: "Z.ai", thinking: { supported: true } },
    { model_id: "z-ai/glm-5.3", label: "GLM 5.3", group: "Z.ai", thinking: { supported: true } },
    { model_id: "z-ai/glm-5.3-flashx-legal", label: "GLM 5.3 FlashX Legal", group: "Z.ai", thinking: { supported: true } },
    { model_id: "z-ai/glm-5.3-flashx", label: "GLM 5.3 FlashX", group: "Z.ai", thinking: { supported: true } },
    { model_id: "z-ai/glm-5.3-flash", label: "GLM 5.3 Flash", group: "Z.ai", thinking: { supported: true } },
    { model_id: "z-ai/glm-5.2", label: "GLM 5.2", group: "Z.ai", thinking: { supported: true } },
    { model_id: "z-ai/glm-5.1", label: "GLM 5.1", group: "Z.ai", thinking: { supported: true } },
    { model_id: "z-ai/glm-5-turbo", label: "GLM 5 Turbo", group: "Z.ai", thinking: { supported: true } },
    { model_id: "z-ai/glm-5v-turbo", label: "GLM 5V Turbo", group: "Z.ai", thinking: { supported: true } },
    { model_id: "z-ai/glm-5", label: "GLM 5", group: "Z.ai", thinking: { supported: true } },
    { model_id: "z-ai/glm-4.7", label: "GLM 4.7", group: "Z.ai", thinking: { supported: true } },
    { model_id: "z-ai/glm-4.7-flash", label: "GLM 4.7 Flash", group: "Z.ai", thinking: { supported: true } },
    { model_id: "z-ai/glm-4.6", label: "GLM 4.6", group: "Z.ai", thinking: { supported: true } },
    { model_id: "z-ai/glm-4.6v", label: "GLM 4.6V", group: "Z.ai", thinking: { supported: true } },
    { model_id: "z-ai/glm-4.5", label: "GLM 4.5", group: "Z.ai", thinking: { supported: true } },
    { model_id: "z-ai/glm-4.5-air", label: "GLM 4.5 Air", group: "Z.ai", thinking: { supported: true } },
    { model_id: "z-ai/glm-4.5v", label: "GLM 4.5V", group: "Z.ai", thinking: { supported: true } }
  ].freeze

  REASONING_OPTIONS = {
    none: { value: "none", label: "None", description: "Disable additional model reasoning." },
    minimal: { value: "minimal", label: "Minimal", description: "Use the smallest available reasoning allowance." },
    low: { value: "low", label: "Low", description: "Faster responses with lighter reasoning." },
    medium: { value: "medium", label: "Medium", description: "Balance speed and reasoning depth." },
    high: { value: "high", label: "High", description: "Use more reasoning for difficult or ambiguous work." },
    xhigh: { value: "xhigh", label: "Extra high", description: "Use extra reasoning depth for complex work." },
    max: { value: "max", label: "Max", description: "Use the model's maximum reasoning depth." },
    ultra: { value: "ultra", label: "Ultra", description: "Use maximum reasoning with automatic task delegation." }
  }.freeze

  REASONING_PROFILES = {
    openai_ultra: {
      label: "Reasoning effort",
      default: "medium",
      options: %i[low medium high xhigh max ultra]
    },
    openai_max: {
      label: "Reasoning effort",
      default: "medium",
      options: %i[low medium high xhigh max]
    },
    openai_xhigh: {
      label: "Reasoning effort",
      default: "medium",
      options: %i[low medium high xhigh]
    },
    openai_legacy: {
      label: "Reasoning effort",
      default: "medium",
      options: %i[minimal low medium high xhigh]
    },
    anthropic: {
      label: "Effort",
      default: "high",
      options: %i[low medium high xhigh max]
    },
    anthropic_fable: {
      label: "Effort",
      default: "high",
      options: %i[low medium high xhigh max ultra]
    },
    gemini_full: {
      label: "Thinking level",
      default: "medium",
      options: %i[minimal low medium high]
    },
    gemini_pro: {
      label: "Thinking level",
      default: "high",
      options: %i[low medium high]
    },
    gemini_hydrogen: {
      label: "Thinking level",
      default: "high",
      options: %i[low medium high xhigh]
    },
    gemini_helium: {
      label: "Thinking level",
      default: "high",
      options: %i[minimal low medium high xhigh]
    },
    grok: {
      label: "Reasoning effort",
      default: "high",
      options: %i[none low medium high]
    },
    grok_multi_agent: {
      label: "Reasoning effort",
      default: "high",
      options: %i[low medium high xhigh]
    },
    # Off rejects K3.1 or silently selects K2.8 for the other Code models.
    # Use the detailed model page's defaults, not its inconsistent overview.
    kimi_code: {
      label: "Reasoning effort",
      default: "high",
      options: %i[low high max]
    },
    kimi_code_fixed: {
      label: "Thinking mode",
      default: "high",
      options: %i[high],
      labels: { high: "On (fixed)" }
    },
    thinking_mode: {
      label: "Thinking mode",
      default: "high",
      options: %i[none high],
      labels: { none: "Off", high: "On" }
    }
  }.freeze

  included do
    const_set(:MODELS, MODELS) unless const_defined?(:MODELS, false)
  end

  class_methods do
    def model_config(model_id)
      Chat::ModelSelection::MODELS.find { |m| m[:model_id] == model_id }
    end

    def supports_thinking?(model_id)
      model_config(model_id)&.dig(:thinking, :supported) == true
    end

    def reasoning_effort_config(model_id)
      profile = reasoning_profile_for(model_id)
      return nil unless profile

      labels = profile.fetch(:labels, {})
      {
        label: profile.fetch(:label),
        default: profile.fetch(:default),
        options: profile.fetch(:options).map do |effort|
          REASONING_OPTIONS.fetch(effort).merge(label: labels.fetch(effort, REASONING_OPTIONS.fetch(effort)[:label]))
        end
      }
    end

    # The effort values a model accepts, [] when it has no such setting.
    def reasoning_effort_values(model_id)
      reasoning_profile_for(model_id)&.fetch(:options)&.map(&:to_s) || []
    end

    def supports_audio_input?(model_id)
      model_config(model_id)&.dig(:audio_input) == true
    end

    def supports_pdf_input?(model_id)
      # xAI's API doesn't support PDF file attachments (no 'file' content type).
      # For these providers, PDFs are extracted to text before sending.
      !model_id.start_with?("x-ai/")
    end

    def requires_direct_api_for_thinking?(model_id)
      model_config(model_id)&.dig(:thinking, :requires_direct_api) == true
    end

    def provider_model_id(model_id)
      config = model_config(model_id)
      config&.dig(:provider_model_id) || config&.dig(:thinking, :provider_model_id) || model_id.to_s.sub(%r{^.+/}, "")
    end

    def resolve_provider(model_id)
      ResolvesProvider.resolve_provider(model_id)
    end

    private

    def reasoning_profile_for(model_id)
      case model_id
      when "kimi-code/k3.1-pro", "kimi-code/k3.1-pro-highspeed", "kimi-code/k3", "kimi-code/k3-256k"
        REASONING_PROFILES[:kimi_code]
      when "moonshotai/kimi-k3.2-flash"
        # OpenRouter answers 400 when reasoning is off for this model.
        REASONING_PROFILES[:kimi_code]
      when "kimi-code/kimi-for-coding"
        REASONING_PROFILES[:kimi_code].merge(default: "max")
      when "kimi-code/kimi-for-coding-highspeed"
        REASONING_PROFILES[:kimi_code_fixed]
      when "openai/gpt-6.1-sol", "openai/gpt-6.1-sol-pro", "openai/gpt-6.1-terra", "openai/gpt-6-sol", "openai/gpt-6-sol-pro", "openai/gpt-6-luna", "openai/gpt-6-luna-pro"
        REASONING_PROFILES[:openai_max].merge(options: %i[none low medium high xhigh max])
      when "openai/gpt-6-astra-pro", "openai/gpt-6.3-astra", "openai/gpt-6.2-astra", "openai/gpt-6.2-sol"
        REASONING_PROFILES[:openai_max]
      when "anthropic/claude-fable-5.2", "anthropic/claude-fable-5.1"
        REASONING_PROFILES[:anthropic]
      when "x-ai/grok-4.7"
        REASONING_PROFILES[:grok_multi_agent]
      when "openai/gpt-5.6-sol"
        REASONING_PROFILES[:openai_ultra].merge(default: "low")
      when "openai/gpt-6-astra", "openai/gpt-5.6-terra"
        REASONING_PROFILES[:openai_ultra]
      when "openai/gpt-5.6-luna"
        REASONING_PROFILES[:openai_max]
      when %r{\Aopenai/gpt-(?:5\.5|5\.4)}
        REASONING_PROFILES[:openai_xhigh]
      when %r{\Aopenai/(?:gpt-5|o[134])}
        REASONING_PROFILES[:openai_legacy]
      when "anthropic/claude-fable-5"
        REASONING_PROFILES[:anthropic_fable]
      when %r{\Aanthropic/claude-(?:sonnet-[45]|opus-[45]|haiku-5)}
        REASONING_PROFILES[:anthropic]
      when %r{\Agoogle/gemini-(?:3\.[5-8]-flash|3\.1-flash|3-flash)}
        REASONING_PROFILES[:gemini_full]
      when "google/gemini-helium"
        REASONING_PROFILES[:gemini_helium]
      when "google/gemini-4-hydrogen", "google/gemini-4-neon"
        REASONING_PROFILES[:gemini_hydrogen]
      when %r{\Agoogle/gemini-(?:4-carbon|4-argon|3\.1-pro|3-pro)}
        REASONING_PROFILES[:gemini_pro]
      when %r{\Ax-ai/grok-.*multi-agent}
        REASONING_PROFILES[:grok_multi_agent]
      when %r{\Ax-ai/grok-}
        REASONING_PROFILES[:grok]
      when %r{\A(?:amazon|deepseek|inception|meta|mistralai|moonshotai|minimax|prism-ml|qwen|thinkingmachines|xiaomi|z-ai)/}
        REASONING_PROFILES[:thinking_mode] if supports_thinking?(model_id)
      end
    end
  end

  def model_id=(value)
    self.model_id_string = value
    self.ai_model = nil
  end

  def model_id
    model_id_string_value
  end

  def model_label
    model = self.class.model_config(model_id_string_value)
    model ? model[:label] : model_id_string_value
  end

  # Returns the friendly model name, or nil if not found in MODELS list
  def ai_model_name
    model = self.class.model_config(model_id_string_value)
    model&.dig(:label)
  end

  # Existing records can still reference the historical model catalogue.
  def model_id_string_value
    ai_model&.model_id || model_id_string
  end

end
