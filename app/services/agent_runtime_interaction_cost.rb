class AgentRuntimeInteractionCost

  PRICING_AS_OF = Date.new(2026, 8, 15)
  UPDATED_PRICING_AS_OF = Date.new(2026, 9, 27)
  UPDATED_MODELS = %w[
    anthropic/claude-opus-5.5 openai/gpt-6-astra openai/gpt-6-sol
    openai/gpt-6-luna google/gemini-3.8-flash
  ].freeze
  OCTOBER_PRICING_AS_OF = Date.new(2026, 10, 26)
  OCTOBER_MODELS = %w[
    qwen/qwen3.8-max qwen/qwen3.8-max-prime z-ai/glm-5.3 z-ai/glm-5.3-prime
  ].freeze
  NOVEMBER_PRICING_AS_OF = Date.new(2026, 11, 3)
  NOVEMBER_MODELS = %w[z-ai/glm-5.3-flashx-legal].freeze
  NOVEMBER_9_PRICING_AS_OF = Date.new(2026, 11, 9)
  NOVEMBER_9_MODELS = %w[anthropic/claude-fable-5.2].freeze
  NOVEMBER_11_PRICING_AS_OF = Date.new(2026, 11, 11)
  NOVEMBER_11_MODELS = %w[google/gemini-4-carbon].freeze
  NOVEMBER_13_PRICING_AS_OF = Date.new(2026, 11, 13)
  NOVEMBER_13_MODELS = %w[google/gemini-4-hydrogen thinkingmachines/inkling-2-small].freeze
  NOVEMBER_16_PRICING_AS_OF = Date.new(2026, 11, 16)
  NOVEMBER_16_MODELS = %w[qwen/qwen4-max].freeze
  NOVEMBER_19_PRICING_AS_OF = Date.new(2026, 11, 19)
  NOVEMBER_19_MODELS = %w[google/gemini-4-neon].freeze
  DECEMBER_2_PRICING_AS_OF = Date.new(2026, 12, 2)
  DECEMBER_2_MODELS = %w[amazon/ergo-1.0].freeze
  DECEMBER_3_PRICING_AS_OF = Date.new(2026, 12, 3)
  DECEMBER_3_MODELS = %w[z-ai/glm-5.4].freeze
  DECEMBER_5_PRICING_AS_OF = Date.new(2026, 12, 5)
  DECEMBER_5_MODELS = %w[qwen/qwen4-35b-a3b].freeze
  DECEMBER_19_PRICING_AS_OF = Date.new(2026, 12, 19)
  DECEMBER_19_MODELS = %w[google/gemini-helium].freeze
  DECEMBER_21_PRICING_AS_OF = Date.new(2026, 12, 21)
  DECEMBER_21_MODELS = %w[anthropic/claude-opus-5.6 anthropic/claude-sonnet-5.6].freeze
  DECEMBER_26_PRICING_AS_OF = Date.new(2026, 12, 26)
  DECEMBER_26_MODELS = %w[moonshotai/kimi-k3.2-flash].freeze
  DECEMBER_31_PRICING_AS_OF = Date.new(2026, 12, 31)
  DECEMBER_31_MODELS = %w[prism-ml/ternary-bonsai-2-9b qwen/qwen3.8-flash].freeze
  TOKENS_PER_MILLION = BigDecimal("1000000")

  # Public list prices in USD per million tokens, taken from the route's
  # provider pricing or the OpenRouter catalog on PRICING_AS_OF.
  # UPDATED_MODELS were reverified separately; sources and estimate limits
  # are recorded in docs/interaction-cost-pricing.md.
  #
  # Keep the rules ordered from most specific to least specific.
  PRICE_RULES = [
    [ /\A(?:anthropic\/)?claude-opus-5[-.]6\z/, "anthropic/claude-opus-5.6", 4, 20 ],
    [ /\A(?:anthropic\/)?claude-sonnet-5[-.]6\z/, "anthropic/claude-sonnet-5.6", 2, 10 ],
    [ /\A(?:anthropic\/)?claude-opus-5[-.]5\z/, "anthropic/claude-opus-5.5", 4, 20 ],
    [ /(?:anthropic\/)?claude-opus-5\z/, "anthropic/claude-opus-5", 5, 25 ],
    [ /\A(?:anthropic\/)?claude-fable-5[-.]2\z/, "anthropic/claude-fable-5.2", 8, 40 ],
    [ /(?:anthropic\/)?claude-fable-5/, "anthropic/claude-fable-5", 10, 50 ],
    [ /(?:anthropic\/)?claude-sonnet-5/, "anthropic/claude-sonnet-5", 2, 10 ],
    [ /(?:anthropic\/)?claude-opus-4[-.]8/, "anthropic/claude-opus-4.8", 5, 25 ],
    [ /(?:anthropic\/)?claude-opus-4[-.]7/, "anthropic/claude-opus-4.7", 5, 25 ],
    [ /(?:anthropic\/)?claude-opus-4[-.]6/, "anthropic/claude-opus-4.6", 5, 25 ],
    [ /(?:anthropic\/)?claude-opus-4[-.]5/, "anthropic/claude-opus-4.5", 5, 25 ],
    [ /(?:anthropic\/)?claude-sonnet-4[-.]6/, "anthropic/claude-sonnet-4.6", 3, 15 ],
    [ /(?:anthropic\/)?claude-sonnet-4[-.]5/, "anthropic/claude-sonnet-4.5", 3, 15 ],
    [ /\A(?:anthropic\/)?claude-haiku-5[-.]5\z/, "anthropic/claude-haiku-5.5", 0.1, 0.5 ],
    [ /(?:anthropic\/)?claude-haiku-4[-.]5/, "anthropic/claude-haiku-4.5", 1, 5 ],
    [ /(?:anthropic\/)?claude-opus-4[-.]1/, "anthropic/claude-opus-4.1", 15, 75 ],
    [ /(?:anthropic\/)?claude-opus-4(?:-\d{8})?\z/, "anthropic/claude-opus-4", 15, 75 ],
    [ /(?:anthropic\/)?claude-sonnet-4(?:-\d{8})?\z/, "anthropic/claude-sonnet-4", 3, 15 ],

    [ /\A(?:openai\/)?gpt-6\.3-astra\z/, "openai/gpt-6.3-astra", 8, 40 ],
    [ /\A(?:openai\/)?gpt-6\.2-astra\z/, "openai/gpt-6.2-astra", 8, 40 ],
    [ /\A(?:openai\/)?gpt-6\.2-sol\z/, "openai/gpt-6.2-sol", 2, 10 ],
    [ /\A(?:openai\/)?gpt-6-astra\z/, "openai/gpt-6-astra", 10, 50 ],
    [ /\A(?:openai\/)?gpt-6\.1-sol\z/, "openai/gpt-6.1-sol", 2, 10 ],
    [ /\A(?:openai\/)?gpt-6\.1-terra\z/, "openai/gpt-6.1-terra", 1, 5 ],
    [ /\A(?:openai\/)?gpt-6-sol\z/, "openai/gpt-6-sol", 2, 10 ],
    [ /\A(?:openai\/)?gpt-6-luna\z/, "openai/gpt-6-luna", 0.1, 0.5 ],
    [ /(?:openai\/)?gpt-5\.6-sol(?:-pro)?\z/, "openai/gpt-5.6-sol", 5, 30 ],
    [ /(?:openai\/)?gpt-5\.6-terra(?:-pro)?\z/, "openai/gpt-5.6-terra", 2.5, 15 ],
    [ /(?:openai\/)?gpt-5\.6-luna(?:-pro)?\z/, "openai/gpt-5.6-luna", 1, 6 ],
    [ /(?:openai\/)?gpt-5\.5-pro\z/, "openai/gpt-5.5-pro", 30, 180 ],
    [ /(?:openai\/)?gpt-5\.5\z/, "openai/gpt-5.5", 5, 30 ],
    [ /(?:openai\/)?gpt-5\.4-mini\z/, "openai/gpt-5.4-mini", 0.75, 4.5 ],
    [ /(?:openai\/)?gpt-5\.4-nano\z/, "openai/gpt-5.4-nano", 0.2, 1.25 ],
    [ /(?:openai\/)?gpt-5\.4\z/, "openai/gpt-5.4", 2.5, 15 ],
    [ /(?:openai\/)?gpt-5\.3-(?:chat|codex)\z/, "openai/gpt-5.3", 1.75, 14 ],
    [ /(?:openai\/)?gpt-5\.2(?:-chat|-codex)?\z/, "openai/gpt-5.2", 1.75, 14 ],
    [ /(?:openai\/)?gpt-5\.1-codex-mini\z/, "openai/gpt-5.1-codex-mini", 0.25, 2 ],
    [ /(?:openai\/)?gpt-5\.1(?:-chat|-codex|-codex-max)?\z/, "openai/gpt-5.1", 1.25, 10 ],
    [ /(?:openai\/)?gpt-5-mini\z/, "openai/gpt-5-mini", 0.25, 2 ],
    [ /(?:openai\/)?gpt-5-nano\z/, "openai/gpt-5-nano", 0.05, 0.4 ],
    [ /(?:openai\/)?gpt-5(?:-chat|-codex)?\z/, "openai/gpt-5", 1.25, 10 ],
    [ /(?:openai\/)?gpt-4\.1-mini\z/, "openai/gpt-4.1-mini", 0.4, 1.6 ],
    [ /(?:openai\/)?gpt-4\.1-nano\z/, "openai/gpt-4.1-nano", 0.1, 0.4 ],
    [ /(?:openai\/)?gpt-4\.1\z/, "openai/gpt-4.1", 2, 8 ],
    [ /(?:openai\/)?gpt-4o-mini(?:-\d{4}-\d{2}-\d{2})?\z/, "openai/gpt-4o-mini", 0.15, 0.6 ],
    [ /(?:openai\/)?gpt-4o(?:-\d{4}-\d{2}-\d{2})?\z/, "openai/gpt-4o", 2.5, 10 ],

    [ /\A(?:google\/)?gemini-helium\z/, "google/gemini-helium", 1.5, 7.5 ],
    [ /\A(?:google\/)?gemini-4-neon\z/, "google/gemini-4-neon", 3, 15 ],
    [ /\A(?:google\/)?gemini-4-hydrogen\z/, "google/gemini-4-hydrogen", 1.5, 7.5 ],
    [ /\A(?:google\/)?gemini-4-carbon\z/, "google/gemini-4-carbon", 2, 10 ],
    [ /\A(?:google\/)?gemini-4-argon\z/, "google/gemini-4-argon", 2, 10 ],
    [ /\A(?:google\/)?gemini-3\.8-flash\z/, "google/gemini-3.8-flash", 0.75, 3.75 ],
    [ /(?:google\/)?gemini-3\.7-flash\z/, "google/gemini-3.7-flash", 0.75, 3.75 ],
    [ /(?:google\/)?gemini-3\.5-flash\z/, "google/gemini-3.5-flash", 1.5, 9 ],
    [ /(?:google\/)?gemini-3\.1-pro-preview\z/, "google/gemini-3.1-pro-preview", 2, 12 ],
    [ /(?:google\/)?gemini-3\.1-flash-lite\z/, "google/gemini-3.1-flash-lite", 0.25, 1.5 ],
    [ /(?:google\/)?gemini-3-flash-preview\z/, "google/gemini-3-flash-preview", 0.5, 3 ],
    [ /(?:google\/)?gemini-2\.5-pro\z/, "google/gemini-2.5-pro", 1.25, 10 ],
    [ /(?:google\/)?gemini-2\.5-flash-lite\z/, "google/gemini-2.5-flash-lite", 0.1, 0.4 ],
    [ /(?:google\/)?gemini-2\.5-flash\z/, "google/gemini-2.5-flash", 0.3, 2.5 ],

    [ /(?:x-ai\/)?grok-4\.6\z/, "x-ai/grok-4.6", 2, 6 ],
    [ /(?:x-ai\/)?grok-4\.5\z/, "x-ai/grok-4.5", 2, 6 ],
    [ /(?:x-ai\/)?grok-4\.20(?:-multi-agent)?\z/, "x-ai/grok-4.20", 1.25, 2.5 ],
    [ /(?:x-ai\/)?grok-4\.3\z/, "x-ai/grok-4.3", 1.25, 2.5 ],

    [ /deepseek\/deepseek-v4-pro\z/, "deepseek/deepseek-v4-pro", 0.435, 0.87 ],
    [ /\A(?:deepseek\/)?deepseek-v4\.1-flash-1214\z/, "deepseek/deepseek-v4.1-flash-1214", 0.15, 0.6 ],
    [ /\A(?:deepseek\/)?deepseek-v4\.1-flash-1017\z/, "deepseek/deepseek-v4.1-flash-1017", 0.15, 0.6 ],
    [ /mistralai\/mistral-large-2512\z/, "mistralai/mistral-large-2512", 0.5, 1.5 ],
    [ /\A(?:mistralai\/)?mistral-5-flash\z/, "mistralai/mistral-5-flash", 0.21, 0.6 ],
    [ /\A(?:mistralai\/)?mistral-5-nano\z/, "mistralai/mistral-5-nano", 0.105, 0.3 ],
    [ /\A(?:meta\/)?muse-wonder\z/, "meta/muse-wonder", 4, 20 ],
    [ /\A(?:meta\/)?muse-spark-open\z/, "meta/muse-spark-open", 1.25, 4.25 ],
    [ /\A(?:meta\/)?muse-ember\z/, "meta/muse-ember", 0.1, 0.5 ],
    [ /\A(?:meta\/)?muse-ember-1\.1\z/, "meta/muse-ember-1.1", 0.07, 0.35 ],
    [ /\A(?:meta\/)?muse-glimmer-1\.5\z/, "meta/muse-glimmer-1.5", 0.3, 1.2 ],
    [ /meta-llama\/llama-4-maverick\z/, "meta-llama/llama-4-maverick", 0.2, 0.8 ],
    [ /\A(?:minimax\/)?minimax-m4\z/, "minimax/minimax-m4", 0.8, 3.1 ],
    [ /\A(?:minimax\/)?minimax-m3\.1-flash\z/, "minimax/minimax-m3.1-flash", 0.15, 0.6 ],
    [ /\A(?:inception\/)?mercury-3\z/, "inception/mercury-3", 0.1, 0.35 ],
    [ /\A(?:amazon\/)?ergo-1\.0\z/, "amazon/ergo-1.0", 1, 3 ],
    [ /\A(?:thinkingmachines\/)?inkling-2-small\z/, "thinkingmachines/inkling-2-small", 0.3, 1 ],
    [ /minimax\/minimax-m3\z/, "minimax/minimax-m3", 0.3, 1.2 ],
    [ /\A(?:moonshotai\/)?kimi-k3\.2-flash\z/, "moonshotai/kimi-k3.2-flash", 0.3, 1.2 ],
    [ /\A(?:moonshotai\/)?kimi-k3\.1-pro\z/, "moonshotai/kimi-k3.1-pro", 2, 10 ],
    [ /moonshotai\/kimi-k2\.7-code\z/, "moonshotai/kimi-k2.7-code", 0.82, 3.75 ],
    [ /\A(?:qwen\/)?qwen4-max(?:-\d{8})?\z/, "qwen/qwen4-max", 1.5, 4.5 ],
    [ /\A(?:qwen\/)?qwen4-35b-a3b(?:-\d{8})?\z/, "qwen/qwen4-35b-a3b", 0.06, 0.36 ],
    [ /\A(?:qwen\/)?qwen3\.8-max-prime\z/, "qwen/qwen3.8-max-prime", 4, 12 ],
    [ /\A(?:qwen\/)?qwen3\.8-max(?:-\d{4})?\z/, "qwen/qwen3.8-max", 2, 6 ],
    [ /qwen\/qwen3\.7-max\z/, "qwen/qwen3.7-max", 1.475, 4.425 ],
    [ /qwen\/qwen3\.8-omni-flash\z/, "qwen/qwen3.8-omni-flash", 0.15, 0.47 ],
    [ /\A(?:qwen\/)?qwen3\.8-flash(?:-\d{8})?\z/, "qwen/qwen3.8-flash", 0.15, 0.47 ],
    [ /\A(?:prism-ml\/)?ternary-bonsai-2-9b(?:-\d{8})?\z/, "prism-ml/ternary-bonsai-2-9b", 0.08, 0.13 ],
    [ /\A(?:z-ai\/)?glm-5\.4\z/, "z-ai/glm-5.4", 1.4, 4.4 ],
    [ /\A(?:z-ai\/)?glm-5\.3-prime\z/, "z-ai/glm-5.3-prime", 2.8, 8.8 ],
    [ /\A(?:z-ai\/)?glm-5\.3-flashx-legal\z/, "z-ai/glm-5.3-flashx-legal", 0.37, 1.25 ],
    [ /\A(?:z-ai\/)?glm-5\.3\z/, "z-ai/glm-5.3", 0.0699, 1.4 ],
    [ /z-ai\/glm-5\.2\z/, "z-ai/glm-5.2", 0.8218, 2.5828 ]
  ].map do |pattern, model, input, output|
    {
      pattern: pattern,
      model: model,
      input: BigDecimal(input.to_s),
      output: BigDecimal(output.to_s)
    }.freeze
  end.freeze

  CACHE_READ_RATES = {
    "openai/gpt-6.3-astra" => 0.4,
    "openai/gpt-6.2-astra" => 0.4,
    "openai/gpt-6.2-sol" => 0.1,
    "openai/gpt-6.1-terra" => 0.05,
    "google/gemini-4-argon" => 0.1,
    "google/gemini-4-carbon" => 0.1,
    "google/gemini-4-hydrogen" => 0.075,
    "google/gemini-4-neon" => 0.15,
    "google/gemini-helium" => 0.075,
    "anthropic/claude-opus-5.6" => 0.2,
    "anthropic/claude-sonnet-5.6" => 0.1,
    "anthropic/claude-opus-5.5" => 0.2,
    "anthropic/claude-fable-5.2" => 0.2,
    "google/gemini-3.8-flash" => 0.075,
    "openai/gpt-4.1" => 0.5,
    "openai/gpt-4.1-mini" => 0.1,
    "openai/gpt-4.1-nano" => 0.025,
    "openai/gpt-4o" => 1.25,
    "openai/gpt-4o-mini" => 0.075,
    "google/gemini-3.7-flash" => 0.075,
    "google/gemini-3.5-flash" => 0.15,
    "google/gemini-3.1-pro-preview" => 0.2,
    "google/gemini-3.1-flash-lite" => 0.025,
    "google/gemini-3-flash-preview" => 0.05,
    "google/gemini-2.5-pro" => 0.125,
    "google/gemini-2.5-flash" => 0.03,
    "google/gemini-2.5-flash-lite" => 0.01,
    "deepseek/deepseek-v4-pro" => 0.003625,
    "deepseek/deepseek-v4.1-flash-1214" => 0.003,
    "deepseek/deepseek-v4.1-flash-1017" => 0.003,
    "mistralai/mistral-large-2512" => 0.05,
    "mistralai/mistral-5-flash" => 0.025,
    "mistralai/mistral-5-nano" => 0.0125,
    "meta/muse-wonder" => 0.2,
    "meta/muse-spark-open" => 0.15,
    "meta/muse-ember" => 0.004,
    "meta/muse-ember-1.1" => 0.002,
    "meta/muse-glimmer-1.5" => 0.04,
    "minimax/minimax-m3" => 0.06,
    "minimax/minimax-m4" => 0.05,
    "minimax/minimax-m3.1-flash" => 0.015,
    "inception/mercury-3" => 0.01,
    "amazon/ergo-1.0" => 0.03,
    "thinkingmachines/inkling-2-small" => 0.03,
    "moonshotai/kimi-k3.2-flash" => 0.006,
    "moonshotai/kimi-k3.1-pro" => 0.2,
    "moonshotai/kimi-k2.7-code" => 0.16,
    "qwen/qwen3.7-max" => 0.295,
    "qwen/qwen3.8-omni-flash" => 0.016,
    "qwen/qwen3.8-flash" => 0.016,
    "prism-ml/ternary-bonsai-2-9b" => 0.04,
    "qwen/qwen4-max" => 0.075,
    "qwen/qwen4-35b-a3b" => 0.003,
    "qwen/qwen3.8-max-prime" => 0.5,
    "qwen/qwen3.8-max" => 0.25,
    "z-ai/glm-5.4" => 0.26,
    "z-ai/glm-5.3-prime" => 0.56,
    "z-ai/glm-5.3-flashx-legal" => 0.075,
    "z-ai/glm-5.3" => 0.0689,
    "z-ai/glm-5.2" => 0.15262,
    "x-ai/grok-4.6" => 0.5
  }.transform_values { |rate| BigDecimal(rate.to_s) }.freeze

  CACHE_WRITE_RATES = {
    "openai/gpt-6.3-astra" => 10,
    "openai/gpt-6.2-astra" => 10,
    "openai/gpt-6.2-sol" => 2.5,
    "openai/gpt-6.1-terra" => 1.25,
    "openai/gpt-6-astra" => 12.5,
    "openai/gpt-6-sol" => 2.5,
    "openai/gpt-6-luna" => 0.125,
    "google/gemini-3.7-flash" => 0.16666666666666667,
    "google/gemini-3.5-flash" => 0.08333333333333334,
    "google/gemini-3.1-pro-preview" => 0.375,
    "google/gemini-3.1-flash-lite" => 0.08333333333333334,
    "google/gemini-3-flash-preview" => 0.08333333333333334,
    "google/gemini-2.5-pro" => 0.375,
    "google/gemini-2.5-flash" => 0.08333333333333334,
    "google/gemini-2.5-flash-lite" => 0.08333333333333334,
    "qwen/qwen3.7-max" => 1.84375,
    "qwen/qwen4-max" => 1.875,
    "qwen/qwen4-35b-a3b" => 0.075,
    "qwen/qwen3.8-flash" => 0.2,
    "meta/muse-ember" => 0.125
  }.transform_values { |rate| BigDecimal(rate.to_s) }.freeze

  def initialize(interaction)
    @interaction = interaction
  end

  def call
    # Code Console keys draw on a prepaid allowance. API list prices do not
    # describe either its marginal charge or the amount of quota consumed.
    if interaction.provider == "kimi"
      return {
        status: "estimated", amount_usd: "0.0", currency: "USD",
        pricing_source: "subscription", pricing_model: interaction.model,
        pricing_as_of: nil, components_usd: nil,
        note: "Kimi Code subscription allowance; no metered API charge. This is not a quota or subscription-price estimate."
      }
    end

    return unavailable("usage telemetry is not trigger-local") unless interaction.local_usage?

    price = price_for(interaction.model)
    return unavailable("no price is configured for this model") unless price

    components = {
      uncached_input: component_cost(interaction.uncached_input_tokens, price[:input]),
      cache_creation_input: component_cost(interaction.cache_creation_input_tokens, cache_creation_rate(price)),
      cache_read_input: component_cost(interaction.cache_read_input_tokens, cache_read_rate(price)),
      output: component_cost(interaction.output_tokens, price[:output])
    }
    return unavailable("one or more required token categories are unknown", price) if components.value?(nil)

    {
      status: "estimated",
      amount_usd: decimal(components.values.sum),
      currency: "USD",
      pricing_source: interaction.provider == "openrouter" ? "openrouter" : "direct_api",
      pricing_model: price[:model],
      pricing_as_of: pricing_as_of(price),
      components_usd: components.transform_values { |value| decimal(value) },
      note: "Reasoning tokens are included in output tokens and are not charged twice."
    }
  end

  private

  attr_reader :interaction

  def price_for(model)
    price = PRICE_RULES.find { |rule| model.to_s.match?(rule[:pattern]) }
    # Use the interaction date, not today's date, so historical promotional
    # usage retains its rate. Storage time is not present in token telemetry.
    if price && %w[google/gemini-4-argon google/gemini-4-carbon].include?(price[:model]) &&
        interaction.started_at.to_date >= Date.new(2026, 12, 1)
      price = price.merge(input: price[:input] * 2, output: price[:output] * 2,
        cache_read: BigDecimal("0.2"))
    end
    if price && price[:model] == "google/gemini-3.8-flash" &&
        interaction.started_at.to_date >= Date.new(2027, 1, 1)
      price = price.merge(input: price[:input] * 2, output: price[:output] * 2,
        cache_read: BigDecimal("0.15"))
    end
    price
  end

  def pricing_as_of(price)
    model = price&.dig(:model)
    date = if DECEMBER_31_MODELS.include?(model) then DECEMBER_31_PRICING_AS_OF
    elsif DECEMBER_26_MODELS.include?(model) then DECEMBER_26_PRICING_AS_OF
    elsif DECEMBER_21_MODELS.include?(model) then DECEMBER_21_PRICING_AS_OF
    elsif DECEMBER_19_MODELS.include?(model) then DECEMBER_19_PRICING_AS_OF
    elsif DECEMBER_5_MODELS.include?(model) then DECEMBER_5_PRICING_AS_OF
    elsif DECEMBER_3_MODELS.include?(model) then DECEMBER_3_PRICING_AS_OF
    elsif DECEMBER_2_MODELS.include?(model) then DECEMBER_2_PRICING_AS_OF
    elsif NOVEMBER_19_MODELS.include?(model) then NOVEMBER_19_PRICING_AS_OF
    elsif NOVEMBER_16_MODELS.include?(model) then NOVEMBER_16_PRICING_AS_OF
    elsif NOVEMBER_13_MODELS.include?(model) then NOVEMBER_13_PRICING_AS_OF
    elsif NOVEMBER_11_MODELS.include?(model) then NOVEMBER_11_PRICING_AS_OF
    elsif NOVEMBER_9_MODELS.include?(model) then NOVEMBER_9_PRICING_AS_OF
    elsif NOVEMBER_MODELS.include?(model) then NOVEMBER_PRICING_AS_OF
    elsif OCTOBER_MODELS.include?(model) then OCTOBER_PRICING_AS_OF
    elsif UPDATED_MODELS.include?(model) then UPDATED_PRICING_AS_OF
    else PRICING_AS_OF
    end
    date.iso8601
  end

  def cache_creation_rate(price)
    if interaction.provider == "openrouter" && price[:model] == "google/gemini-4-neon"
      # OpenRouter standard endpoint quote only, as for Hydrogen.
      return BigDecimal("0.0833333333333333")
    end

    if interaction.provider == "openrouter" && price[:model] == "google/gemini-4-hydrogen"
      # OpenRouter standard endpoint quote only; direct explicit caching is
      # unsupported. Unexpected direct creation tokens retain the input fallback.
      return BigDecimal("0.0833333333333333")
    end

    if interaction.provider == "openrouter" && price[:model] == "google/gemini-3.8-flash"
      # The routed catalogue quotes a token write rate; the direct API instead
      # documents storage by token-hour. Do not apply one route's rate to both.
      return BigDecimal("0.0416666666666667") * (price[:input] / BigDecimal("0.75"))
    end

    if interaction.provider == "openrouter" && %w[google/gemini-4-argon google/gemini-4-carbon].include?(price[:model])
      # Routed catalogue write rate at launch ($0.1875 at $2 input), scaled
      # with the scheduled December price change like Gemini 3.8 Flash.
      return BigDecimal("0.1875") * (price[:input] / BigDecimal("2"))
    end

    if anthropic?
      return price[:input] * (interaction.cache_ttl == "1h" ? 2 : BigDecimal("1.25"))
    end

    CACHE_WRITE_RATES.fetch(price[:model], price[:input])
  end

  def cache_read_rate(price)
    return price[:cache_read] if price.key?(:cache_read)
    return CACHE_READ_RATES[price[:model]] if CACHE_READ_RATES.key?(price[:model])
    return price[:input] * BigDecimal("0.1") if anthropic? || openai? || gemini?
    return price[:input] * BigDecimal("0.15") if xai?

    price[:input]
  end

  def anthropic?
    interaction.provider == "anthropic" || interaction.model.to_s.start_with?("anthropic/", "claude-")
  end

  def openai?
    interaction.provider == "openai" || interaction.model.to_s.start_with?("openai/", "gpt-")
  end

  def gemini?
    interaction.provider == "gemini" || interaction.model.to_s.start_with?("google/", "gemini-")
  end

  def xai?
    interaction.provider == "xai" || interaction.model.to_s.start_with?("x-ai/", "grok-")
  end

  def component_cost(tokens, rate_per_million)
    return if tokens.nil?

    BigDecimal(tokens.to_s) * rate_per_million / TOKENS_PER_MILLION
  end

  def decimal(value)
    value.round(8).to_s("F")
  end

  def unavailable(reason, price = nil)
    {
      status: "unavailable",
      amount_usd: nil,
      currency: "USD",
      pricing_source: nil,
      pricing_model: price&.dig(:model),
      pricing_as_of: pricing_as_of(price),
      components_usd: nil,
      note: reason
    }
  end

end
