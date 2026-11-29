require "test_helper"

class ProviderCreditRefusalTest < ActiveSupport::TestCase

  test "evidenced when runtime_failure shows Anthropic, OpenAI or OpenRouter out-of-credit refusal" do
    [
      { "runtime_failure" => { "code" => "invalid_request_error", "message" => "Your credit balance is too low to access the Anthropic API." } },
      { "error_kind" => "subscription_limit", "runtime_failure" => { "code" => "runtime_error", "message" => "API Error: 429 insufficient_quota" } },
      { "runtime_failure" => { "code" => "insufficient_quota", "message" => "billing limit reached" } },
      { "runtime_failure" => { "code" => "runtime_error", "message" => "You exceeded your current quota, please check your plan and billing details." } },
      { "runtime_failure" => { "code" => "runtime_error", "message" => "API Error: 402 Insufficient credits" } },
      { "runtime_failure" => { "code" => "runtime_error", "message" => "HTTP 402 Payment Required" } }
    ].each do |body|
      assert ProviderCreditRefusal.evidenced?(body), body.inspect
    end
  end

  test "not evidenced without matching runtime_failure text" do
    [
      nil,
      { "error_kind" => "provider_credit_exhausted" },
      { "error_kind" => "provider_credit_exhausted", "runtime_failure" => { "code" => "runtime_error", "message" => "tool timed out" } },
      { "runtime_failure" => "Your credit balance is too low" },
      { "runtime_failure" => { "code" => "runtime_error", "message" => "API Error: 429 Rate limit reached" } },
      { "runtime_failure" => { "code" => "runtime_error", "message" => "exit status 402 from script" } }
    ].each do |body|
      assert_not ProviderCreditRefusal.evidenced?(body), body.inspect
    end
  end

end
