require "test_helper"
require "open3"
require "tmpdir"

class AgentRuntimeInteraction::FailureReportTest < ActiveSupport::TestCase

  setup do
    @agent = agents(:research_assistant)
    @agent.update!(runtime: "external", uuid: SecureRandom.uuid_v7, endpoint_url: "https://agent.example.com", trigger_bearer_token: "tr_valid")
    @chat = @agent.account.chats.create!(title: "Failures", manual_responses: true, agents: [ @agent ])
  end

  test "only failed and timed-out runs are failures; busy, lost, cancelled and unfinished runs are neither" do
    assert_equal :failure, live_run("failed").streak_outcome
    assert_equal :failure, live_run("timed_out").streak_outcome
    assert_equal :success, live_run("completed").streak_outcome
    %w[busy outcome_unknown cancelled running queued].each do |state|
      assert_equal :neutral, live_run(state).streak_outcome, state
    end
  end

  test "runs without live activity are read from the result they stored" do
    assert_equal :failure, plain_run(runtime_status: "error", runtime_returncode: 1).streak_outcome
    assert_equal :failure, plain_run(runtime_status: "timeout").streak_outcome
    assert_equal :failure, plain_run(error_class: "Errno::ECONNREFUSED", error_message: "refused").streak_outcome
    assert_equal :success, plain_run(runtime_status: "ok", runtime_returncode: 0).streak_outcome
    assert_equal :neutral, plain_run(runtime_status: "already_running", transport_status: 409).streak_outcome
    assert_equal :neutral, plain_run(runtime_status: "ok", finished_at: nil).streak_outcome
  end

  test "a run refused because the container was paused says paused, and claims no cause" do
    run = live_run("failed", response_body: { "error_kind" => "container_paused" })
    assert_equal "container_paused", run.failure_category
    assert_equal "its container is paused, and what paused it isn't confirmed", run.failure_reason
    assert_no_match(/backup/, run.failure_reason)
  end

  test "the category comes from structured fields only, never from log text" do
    assert_equal "timed_out", live_run("timed_out").failure_category
    assert_equal "runtime_unavailable", live_run("failed", error_class: "Errno::ECONNREFUSED", error_message: "x").failure_category
    assert_equal "runtime_unavailable", live_run("failed", error_class: "Net::OpenTimeout").failure_category
    assert_equal "runtime_unavailable", plain_run(transport_status: 502).failure_category
    assert_equal "runtime_error", live_run("failed", runtime_status: "error", runtime_returncode: 1).failure_category
    assert_equal "authentication_error", live_run("failed", runtime_status: "error", runtime_returncode: 1,
      response_body: { "status" => "error", "error_kind" => "auth_expired" }).failure_category
    assert_equal "unknown", live_run("failed").failure_category
    # Text that looks like a cause is not evidence of one.
    assert_equal "unknown", live_run("failed", stderr: "connection refused: provider 429", error_message: "timeout").failure_category
    assert_nil live_run("completed").failure_category
    assert_nil live_run("busy").failure_category
  end

  test "a model the subscription doesn't offer is its own category, from the runtime's structured kind" do
    refused = live_run("failed", runtime_status: "error", runtime_returncode: 1,
      response_body: { "status" => "error", "error_kind" => "model_unavailable",
        "runtime_failure" => { "code" => "runtime_error", "message" => "Model gemini-4-argon is not available on your plan" } })
    assert_equal "model_unavailable", refused.failure_category
    # The CLI's words in stdout are not the evidence; the runtime's classification is.
    assert_equal "runtime_error", live_run("failed", runtime_status: "error", runtime_returncode: 1,
      stdout: "model gemini-4-argon-medium is not recognized as a known model").failure_category
  end

  test "the card says why when every failure in the streak was a refused model" do
    2.times do
      live_run("failed", runtime_status: "error", runtime_returncode: 1,
        response_body: { "status" => "error", "error_kind" => "model_unavailable",
        "runtime_failure" => { "code" => "runtime_error", "message" => "Model gemini-4-argon is not available on your plan" } })
    end
    card = Agents::RunFailureStreak.call(@agent).as_card_json
    assert_equal 2, card[:count]
    assert card[:model_unavailable]
    assert_not card[:runtime_unavailable]
  end

  test "a house allowance refusal recorded on the run is the run's category, even if the runtime then hung" do
    spent = live_run("failed", runtime_status: "error", runtime_returncode: 1, inference_refusal: "house_allowance_exhausted")
    assert_equal "house_allowance_exhausted", spent.failure_category
    assert_equal "its house allowance is used up for this month", spent.failure_reason
    assert_equal "house_allowance_none", live_run("timed_out", inference_refusal: "house_allowance_none").failure_category
    # A refusal on a run that went on to complete is not a failure.
    assert_nil live_run("completed", inference_refusal: "house_allowance_exhausted").failure_category
    # Absent evidence stays what the other fields say.
    assert_equal "runtime_error", live_run("failed", runtime_status: "error", runtime_returncode: 1).failure_category
    assert_equal "unknown", live_run("failed", inference_refusal: "something_else").failure_category
  end

  test "the house's provider refusing a call is the house's category, not a setup one" do
    refused = live_run("failed", runtime_status: "error", runtime_returncode: 1, inference_refusal: "house_provider_refused")
    assert_equal "house_provider_refused", refused.failure_category
    assert_equal "the house's model provider refused a request it made", refused.failure_reason
    2.times { live_run("failed", inference_refusal: "house_provider_refused") }
    assert_not Agents::RunFailureStreak.call(@agent).as_card_json[:needs_setup]
  end

  test "a scheduled run refused before dispatch for its house allowance says which allowance" do
    refusal = { "status" => "error", "error_kind" => "needs_setup", "error" => "The $10 house allowance is used up." }
    assert_equal "house_allowance_exhausted",
      live_run("failed", response_body: refusal.merge("refusal_code" => "house_allowance_exhausted")).failure_category
    assert_equal "needs_setup", live_run("failed", response_body: refusal).failure_category
    assert_equal "needs_setup", live_run("failed", response_body: refusal.merge("refusal_code" => "house_inference_busy")).failure_category
  end

  test "a runtime error says what the runtime said, without changing the category or the error fields" do
    failure = { "code" => "antigravity_runtime_failed", "message" => "Antigravity invocation failed with status ERROR; last step 7: tool ERROR" }
    run = live_run("failed", runtime_status: "error", runtime_returncode: 1,
      response_body: { "status" => "error", "runtime_failure" => failure })
    assert_equal "runtime_error", run.failure_category
    assert_equal "the run ended in an error (runtime said: antigravity_runtime_failed: " \
      "Antigravity invocation failed with status ERROR; last step 7: tool ERROR)", run.failure_reason
    assert_nil run.error_class
    # Without the field, the reason is the category alone, as before.
    assert_equal "the run ended in an error",
      live_run("failed", runtime_status: "error", runtime_returncode: 1, stdout: "status ERROR").failure_reason
    # Only a runtime error carries it.
    limited = live_run("failed", runtime_status: "error", runtime_returncode: 1,
      response_body: { "status" => "error", "error_kind" => "subscription_limit", "runtime_failure" => failure })
    assert_equal "the run's output looked like its subscription's usage limit", limited.failure_reason
  end

  test "a provider-edge kind is its own category, read ahead of authentication, and its reason says what the runtime said" do
    said = { "code" => "clamp_runtime_failed",
             "message" => "Claude Code reported a failed result: Failed to authenticate. API Error: 403 Attention Required! | Cloudflare" }
    challenge = live_run("failed", runtime_status: "error", runtime_returncode: 1,
      response_body: { "status" => "error", "error_kind" => "provider_challenge", "runtime_failure" => said })
    assert_equal "provider_challenge", challenge.failure_category
    assert_includes challenge.failure_reason, "403"
    assert_includes challenge.failure_reason, "Cloudflare"
    overloaded = live_run("failed", runtime_status: "error", runtime_returncode: 1,
      response_body: { "status" => "error", "error_kind" => "provider_transient" })
    assert_equal "provider_transient", overloaded.failure_category
    assert_equal "its model provider answered with a server error or an overload", overloaded.failure_reason
    # A kind the house doesn't know stays out of the category.
    stray = live_run("failed", runtime_status: "error", runtime_returncode: 1,
      response_body: { "status" => "error", "error_kind" => "provider_whatever" })
    assert_equal "runtime_error", stray.failure_category
  end

  test "the runtime's subscription-limit kind is its own category" do
    limited = live_run("failed", runtime_status: "error", runtime_returncode: 1,
      response_body: { "status" => "error", "error_kind" => "subscription_limit" })
    assert_equal "subscription_limit", limited.failure_category
    assert_equal "the run's output looked like its subscription's usage limit", limited.failure_reason
    assert_nil live_run("completed").failure_reason
  end

  test "allowance refusals count as setup on the card; a mixed streak does not" do
    2.times { live_run("failed", inference_refusal: "house_allowance_exhausted") }
    assert Agents::RunFailureStreak.call(@agent).as_card_json[:needs_setup]
    live_run("failed", runtime_status: "error", runtime_returncode: 1)
    assert_not Agents::RunFailureStreak.call(@agent).as_card_json[:needs_setup]
  end

  test "the card names the cause only when every failure in a complete streak shares an informative one" do
    2.times { live_run("failed", inference_refusal: "house_provider_refused") }
    assert_equal "the house's model provider refused a request it made", Agents::RunFailureStreak.call(@agent).as_card_json[:cause]
    live_run("failed", response_body: { "status" => "error", "error_kind" => "subscription_limit" })
    assert_nil Agents::RunFailureStreak.call(@agent).as_card_json[:cause], "mixed causes name none"
  end

  test "a streak of plain runtime errors gets no cause line on the card" do
    2.times { live_run("failed", runtime_status: "error", runtime_returncode: 1) }
    assert_nil Agents::RunFailureStreak.call(@agent).as_card_json[:cause]
  end

  test "a model refusal is named only when the runtime's own failure shows it (#1118)" do
    said = live_run("failed", runtime_status: "error", runtime_returncode: 1,
      response_body: { "status" => "error", "error_kind" => "model_unavailable",
        "runtime_failure" => { "code" => "runtime_error", "message" => "Model gemini-4-argon is not available on your plan" } })
    assert_equal "model_unavailable", said.failure_category
    assert_equal "its model isn't available on its subscription (runtime said: runtime_error: Model gemini-4-argon is not available on your plan)",
      said.failure_reason

    # A rejection that doesn't say why: no subscription claim, the runtime's words instead.
    rejected = live_run("failed", runtime_status: "error", runtime_returncode: 1,
      response_body: { "status" => "error", "error_kind" => "model_unavailable",
        "runtime_failure" => { "code" => "antigravity_runtime_failed", "message" => "Invalid model selection: gemini-4-argon" } })
    assert_equal "runtime_error", rejected.failure_category
    assert_equal "the run ended in an error (runtime said: antigravity_runtime_failed: Invalid model selection: gemini-4-argon)",
      rejected.failure_reason

    # The tag alone, as a real failed payload carries it (the shim can set it
    # from stdout): the exit code says it failed, not why.
    tag_only = live_run("failed", runtime_status: "error", runtime_returncode: 1,
      response_body: { "status" => "error", "returncode" => 1, "error_kind" => "model_unavailable" })
    assert_equal "unknown", tag_only.failure_category
    assert_equal "the run failed and the cause isn't identified", tag_only.failure_reason

    # The tag plus an unrelated runtime failure: that failure, never the refusal.
    unrelated = live_run("failed", runtime_status: "error", runtime_returncode: 1,
      response_body: { "status" => "error", "error_kind" => "model_unavailable",
        "runtime_failure" => { "code" => "runtime_error", "message" => "tool call exceeded its deadline" } })
    assert_equal "runtime_error", unrelated.failure_category
    refute_includes unrelated.failure_reason, "subscription"

    # A run on a model the house would still allow that failed with nothing
    # structured: no refusal is inferred from the model or the list.
    bare = live_run("failed", response_body: { "status" => "error" }, model: @agent.model_id)
    assert_equal "unknown", bare.failure_category
  end

  test "every category has a cause line" do
    assert_equal AgentRuntimeInteraction::FailureReport::FAILURE_CATEGORIES.sort, RunFailureNotice::NO_REPLY_CAUSES.keys.sort
  end

  test "a BYO API-key out-of-credit refusal is classified from runtime_failure, naming the provider" do
    anthropic_failure = {
      "code" => "invalid_request_error",
      "message" => "Your credit balance is too low to access the Anthropic API. Please go to Plans & Billing to upgrade or purchase credits."
    }
    # Works even with error_kind nil (existing containers / VM residents before image roll).
    anthropic = live_run("failed", provider: "anthropic", provider_auth_mode: "api_key",
      runtime_status: "error", runtime_returncode: 1,
      response_body: { "status" => "error", "runtime_failure" => anthropic_failure })
    assert_equal "provider_credit_exhausted", anthropic.failure_category
    assert_includes anthropic.failure_reason,
      "the account's Anthropic API key is out of credit; the account owner tops it up at the provider"
    assert_includes anthropic.failure_reason, "runtime said: invalid_request_error: Your credit balance is too low"

    # Reclassifies OpenAI 429 insufficient_quota even if an older shim filed it under subscription_limit.
    openai = live_run("failed", provider: "openai", provider_auth_mode: "api_key",
      runtime_status: "error", runtime_returncode: 1,
      response_body: { "status" => "error", "error_kind" => "subscription_limit",
        "runtime_failure" => { "code" => "runtime_error", "message" => "API Error: 429 insufficient_quota" } })
    assert_equal "provider_credit_exhausted", openai.failure_category
    assert_includes openai.failure_reason,
      "the account's OpenAI API key is out of credit; the account owner tops it up at the provider"

    openrouter = live_run("failed", provider: "openrouter", provider_auth_mode: "api_key",
      runtime_status: "error", runtime_returncode: 1,
      response_body: { "status" => "error", "error_kind" => "provider_credit_exhausted",
        "runtime_failure" => { "code" => "runtime_error", "message" => "API Error: 402 Insufficient credits" } })
    assert_equal "provider_credit_exhausted", openrouter.failure_category
    assert_includes openrouter.failure_reason,
      "the account's OpenRouter API key is out of credit; the account owner tops it up at the provider"

    # Mixed providers in the streak fall back to the generic API-key cause.
    card = Agents::RunFailureStreak.call(@agent).as_card_json
    assert_equal "the account's API key is out of credit; the account owner tops it up at the provider", card[:cause]
  end

  test "the card names the provider when every failure in the streak is an out-of-credit BYO key on that provider" do
    anthropic_body = {
      "status" => "error",
      "runtime_failure" => { "code" => "invalid_request_error", "message" => "Your credit balance is too low to access the Anthropic API." }
    }
    2.times do
      live_run("failed", provider: "anthropic", provider_auth_mode: "api_key",
        runtime_status: "error", runtime_returncode: 1, response_body: anthropic_body)
    end
    card = Agents::RunFailureStreak.call(@agent).as_card_json
    assert_equal 2, card[:count]
    assert_equal "the account's Anthropic API key is out of credit; the account owner tops it up at the provider", card[:cause]
    assert_not card[:needs_setup]
  end

  test "provider_credit_exhausted is gated to BYO API-key runs and never inferred from stdout or bare error_kind" do
    credit_body = {
      "status" => "error",
      "error_kind" => "provider_credit_exhausted",
      "runtime_failure" => { "code" => "invalid_request_error", "message" => "Your credit balance is too low to access the Anthropic API." }
    }
    # Subscription run: never claims an API key is out of credit.
    oauth_run = live_run("failed", provider: "anthropic", provider_auth_mode: "oauth_account",
      runtime_status: "error", runtime_returncode: 1, response_body: credit_body)
    assert_equal "runtime_error", oauth_run.failure_category

    # House-gateway or paid-fallback runs: keep their own categories.
    house_run = live_run("failed", provider: "house", provider_auth_mode: "api_key",
      runtime_status: "error", runtime_returncode: 1, response_body: credit_body)
    assert_equal "runtime_error", house_run.failure_category

    fallback_run = live_run("failed", provider: "openrouter", provider_auth_mode: "api_key",
      session_id: "abc-1#{ResidentFallback::Lane::SUFFIX}",
      runtime_status: "error", runtime_returncode: 1, response_body: credit_body)
    assert_equal "runtime_error", fallback_run.failure_category

    # Stdout-only text or bare error_kind without runtime_failure: never classified.
    stdout_only = live_run("failed", provider: "anthropic", provider_auth_mode: "api_key",
      runtime_status: "error", runtime_returncode: 1,
      stdout: "Your credit balance is too low to access the Anthropic API.")
    assert_equal "runtime_error", stdout_only.failure_category

    bare_tag = live_run("failed", provider: "anthropic", provider_auth_mode: "api_key",
      runtime_status: "error", runtime_returncode: 1,
      response_body: { "status" => "error", "error_kind" => "provider_credit_exhausted" })
    assert_equal "runtime_error", bare_tag.failure_category
  end

  test "shim-to-Rails handoff preserves redacted stderr billing evidence through a generic turn.failed event" do
    secret = "sk-proj-SECRET1234567890"
    stderr = "Authorization: Bearer #{secret} API Error: 429 " \
      '{"error":{"type":"insufficient_quota","message":"You exceeded your current quota, please check your plan and billing details."}}'
    generic_event = [ { "type" => "turn.failed", "error" => { "message" => "turn failed" } } ]

    api_key_body = shim_instrumented_response(events: generic_event, stderr: stderr, provider: "openai", auth_mode: "api_key")
    assert_equal "provider_credit_exhausted", api_key_body["error_kind"]
    assert_includes api_key_body.dig("runtime_failure", "message"), "insufficient_quota"
    assert_not_includes api_key_body.dig("runtime_failure", "message"), secret

    run = live_run("failed", provider: "openai", provider_auth_mode: "api_key",
      runtime_status: "error", runtime_returncode: 1, response_body: api_key_body)
    assert_equal "provider_credit_exhausted", run.failure_category
    assert_includes run.failure_reason,
      "the account's OpenAI API key is out of credit; the account owner tops it up at the provider"
    assert_includes run.failure_reason, "insufficient_quota"
    assert_not_includes run.failure_reason, secret

    # Same stderr on an OAuth subscription run stays subscription_limit across the handoff.
    oauth_body = shim_instrumented_response(events: generic_event, stderr: stderr, provider: "openai", auth_mode: "oauth_account")
    assert_equal "subscription_limit", oauth_body["error_kind"]
    oauth_run = live_run("failed", provider: "openai", provider_auth_mode: "oauth_account",
      runtime_status: "error", runtime_returncode: 1, response_body: oauth_body)
    assert_equal "subscription_limit", oauth_run.failure_category

    # Stdout-only billing text with a generic turn.failed event stays runtime_error across the handoff.
    stdout_events = [
      { "type" => "item.completed", "item" => { "type" => "agent_message", "text" => stderr } },
      { "type" => "turn.failed", "error" => { "message" => "turn failed" } }
    ]
    stdout_body = shim_instrumented_response(events: stdout_events, stderr: "", provider: "openai", auth_mode: "api_key")
    assert_not_equal "provider_credit_exhausted", stdout_body["error_kind"]
    assert_not_includes stdout_body.dig("runtime_failure", "message").to_s, "insufficient_quota"
    stdout_run = live_run("failed", provider: "openai", provider_auth_mode: "api_key",
      runtime_status: "error", runtime_returncode: 1, response_body: stdout_body)
    assert_not_equal "provider_credit_exhausted", stdout_run.failure_category
  end

  private

  def shim_instrumented_response(events:, stderr:, provider:, auth_mode:)
    Dir.mktmpdir do |dir|
      script = Rails.root.join("agent-runtime/trigger_shim.py")
      command = <<~PY
        import importlib.util, json, subprocess
        spec = importlib.util.spec_from_file_location("trigger_shim", #{script.to_s.inspect})
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        mod.jsonify = lambda payload: payload
        events = json.loads(#{events.to_json.inspect})
        stdout = "\\n".join(json.dumps(e) for e in events)
        result = subprocess.CompletedProcess(["synthetic-chaos"], 1, stdout, #{stderr.inspect})
        response, _status = mod.instrumented_response(
            session_id="synthetic-session",
            result=result,
            events=mod.parse_events(stdout),
            invocation_text="synthetic prompt",
            usage={},
            runtime={"provider": #{provider.inspect}, "model": "gpt-5"},
            session={"outcome": "legacy_fresh"},
            prompt={"mode": "full"},
            resumed=False,
            fresh_fallback=False,
            roll=None,
            auth_mode=#{auth_mode.inspect},
        )
        print(json.dumps(response))
      PY
      env = {
        "TRIGGER_BEARER_TOKEN" => "tr_test",
        "AGENT_IDENTITY_PATH" => dir,
        "AGENT_REPO_PATH" => dir,
        "CHAOS_HOME" => dir
      }
      stdout, stderr_out, status = Open3.capture3(env, "python3", "-c", command)
      assert status.success?, stderr_out
      JSON.parse(stdout)
    end
  end

  def live_run(state, **attrs)
    finished = state.in?(AgentRuntimeInteraction::TERMINAL_STATES) ? 1.minute.ago : nil
    AgentRuntimeInteraction.create!(
      agent: @agent, chat: @chat, trigger_kind: "conversation", requested_by: "souls.house",
      session_id: "s", started_at: 2.minutes.ago, run_id: SecureRandom.uuid,
      execution_state: state, finished_at: finished, **attrs
    )
  end

  def plain_run(**attrs)
    AgentRuntimeInteraction.create!(
      agent: @agent, chat: @chat, trigger_kind: "conversation", requested_by: "souls.house",
      session_id: "s", started_at: 2.minutes.ago, finished_at: 1.minute.ago, **attrs
    )
  end

end
