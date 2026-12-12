require "test_helper"

class UtilityInferenceTest < ActiveSupport::TestCase

  test "the HTTP client can decode a successful title response" do
    # Stubbing Client#chat would hide incompatibilities between Faraday and json.
    connection = Faraday.new do |http|
      http.response :json
      http.adapter :test do |stub|
        stub.post("/chat/completions") do
          [ 200, { "Content-Type" => "application/json" }, '{"choices":[{"message":{"content":"Bread making"}}]}' ]
        end
      end
    end
    response = VCR.turned_off { connection.post("/chat/completions") }
    assert_equal "Bread making", response.body.dig("choices", 0, "message", "content")
  end

  test "titles use only the account OpenRouter credential and bounded output" do
    account = accounts(:personal_account)
    account.update!(use_system_ai_credentials: false, openrouter_api_key: "account-key")
    captured = {}
    client = Object.new
    client.define_singleton_method(:chat) do |parameters:|
      captured[:parameters] = parameters
      { "choices" => [ { "message" => { "content" => "A new conversation" } } ] }
    end
    OpenAI::Client.stub :new, ->(**options) { captured[:options] = options; client } do
      assert_equal "A new conversation", UtilityInference.title(account: account, system: "Title", user: "Hello")
    end
    assert_equal "account-key", captured[:options][:access_token]
    assert_equal false, captured[:options][:log_errors]
    assert_equal 20, captured[:options][:request_timeout]
    assert_equal "https://openrouter.ai/api/v1", captured[:options][:uri_base]
    assert_equal "google/gemini-2.5-flash", captured[:parameters][:model]
    assert_equal 1_000, captured[:parameters][:max_tokens]
    assert_equal({ effort: "none" }, captured[:parameters][:reasoning])
  end

  test "house calls use the house inference key, pinned to one provider with retention denied" do
    captured = {}
    client = Object.new
    client.define_singleton_method(:chat) do |parameters:|
      captured[:parameters] = parameters
      { "choices" => [ { "message" => { "content" => "{}" } } ] }
    end
    HouseInference::Offering.stub :key, "house-key" do
      Account.stub :system_ai_api_key, ->(*) { flunk "Not the site utility key" } do
        OpenAI::Client.stub :new, ->(**options) { captured[:options] = options; client } do
          assert_equal "{}", UtilityInference.house_chat(model: "anthropic/claude-haiku-5.5", provider: "anthropic", system: "S", user: "U")
        end
      end
    end
    assert_equal "house-key", captured[:options][:access_token]
    assert_equal "https://openrouter.ai/api/v1", captured[:options][:uri_base]
    assert_equal({ only: [ "anthropic" ], allow_fallbacks: false, data_collection: "deny" }, captured[:parameters][:provider])
    assert_equal "anthropic/claude-haiku-5.5", captured[:parameters][:model]
    assert_equal 1_000, captured[:parameters][:max_tokens]
    assert_equal({ effort: "none" }, captured[:parameters][:reasoning], "reasoning would eat the budget and leave no answer")
  end

  test "house calls without a house key make no request" do
    HouseInference::Offering.stub :key, nil do
      OpenAI::Client.stub :new, ->(*) { flunk "No request expected" } do
        assert_raises(UtilityInference::MissingCredentials) do
          UtilityInference.house_chat(model: "m", provider: "p", system: "S", user: "U")
        end
      end
    end
  end

  test "missing account credentials never borrow system credentials without permission" do
    account = accounts(:personal_account)
    account.update!(use_system_ai_credentials: false, openrouter_api_key: nil)
    Account.stub :system_ai_api_key, ->(*) { flunk "System fallback not permitted" } do
      OpenAI::Client.stub :new, ->(*) { flunk "No request expected" } do
        assert_nil UtilityInference.title(account: account, system: "Title", user: "Hello")
      end
    end
  end

  test "allowed account fallback uses system key" do
    account = accounts(:personal_account)
    account.update!(use_system_ai_credentials: true, openrouter_api_key: nil)
    Account.stub :system_ai_api_key, ->(provider) { assert_equal :openrouter, provider; "system-key" } do
      assert_equal "system-key", account.ai_api_key(:openrouter)
    end
  end

  test "moderation uses the site OpenAI credential and explicit model" do
    client = Minitest::Mock.new
    client.expect :moderations, { "results" => [ { "category_scores" => { "hate" => 0.01 } } ] },
      parameters: { model: "omni-moderation-latest", input: "Hello" }
    Account.stub :system_ai_api_key, ->(provider) { assert_equal :openai, provider; "site-key" } do
      OpenAI::Client.stub :new, ->(**options) {
        assert_equal "site-key", options[:access_token]
        assert_equal "https://api.openai.com/v1", options[:uri_base]
        client
      } do
        assert_equal({ "hate" => 0.01 }, UtilityInference.moderate("Hello"))
      end
    end
    client.verify
  end

  test "empty and invalid moderation results never mark messages moderated" do
    chat = Chat.create!(account: accounts(:personal_account), title: "Utility test")
    message = chat.messages.create!(role: "assistant", content: "Hello")
    [ {}, { "results" => [] }, { "results" => [ { "category_scores" => {} } ] },
      { "results" => [ { "category_scores" => { "hate" => "invalid" } } ] } ].each do |response|
      client = Object.new
      client.define_singleton_method(:moderations) { |**| response }
      Account.stub :system_ai_api_key, "key" do
        OpenAI::Client.stub :new, client do
          assert_raises(UtilityInference::InvalidResponse) { ModerateMessageJob.perform_now(message) }
        end
      end
      assert_nil message.reload.moderated_at
    end
  end

  test "input limit rejects before opening a client" do
    OpenAI::Client.stub :new, ->(*) { flunk "No request expected" } do
      assert_raises(UtilityInference::InputTooLong) { UtilityInference.moderate("x" * 32_001) }
    end
  end

  test "placeholder credentials are not passed to an HTTP client" do
    Account.stub :system_ai_api_key, "<OPENAI_API_KEY>" do
      OpenAI::Client.stub :new, ->(*) { flunk "No request expected" } do
        assert_raises(UtilityInference::MissingCredentials) { UtilityInference.moderate("Hello") }
      end
    end
  end

  test "empty utility responses raise instead of fabricating content" do
    client = Object.new
    client.define_singleton_method(:chat) { |**| { "choices" => [] } }
    Account.stub :system_ai_api_key, "site-key" do
      OpenAI::Client.stub :new, client do
        assert_raises(UtilityInference::InvalidResponse) do
          UtilityInference.classify(model: SafeguardResponseCheck::CLASSIFIER_MODEL, prompt: "Candidate")
        end
      end
    end
  end

  test "classifier uses site OpenRouter key and leaves verdict parsing to the caller" do
    client = Minitest::Mock.new
    client.expect :chat, { "choices" => [ { "message" => { "content" => "PASS\nSpecific reply" } } ] },
      parameters: { model: SafeguardResponseCheck::CLASSIFIER_MODEL,
        messages: [ { role: "user", content: "Candidate" } ],
        max_tokens: 1_000, reasoning: { effort: "none" } }
    Account.stub :system_ai_api_key, ->(provider) { assert_equal :openrouter, provider; "site-key" } do
      OpenAI::Client.stub :new, client do
        assert_equal "PASS\nSpecific reply",
          UtilityInference.classify(model: SafeguardResponseCheck::CLASSIFIER_MODEL, prompt: "Candidate")
      end
    end
    client.verify
  end

  test "structured calls pin model effort schema and use only the house key" do
    captured = {}
    fake = Object.new
    fake.define_singleton_method(:chat) do |parameters:|
      captured[:parameters] = parameters
      { "choices" => [ { "message" => { "content" => '{"decisions":[]}' } } ] }
    end
    Account.stub :system_ai_api_key, ->(provider) { assert_equal :openrouter, provider; "site-key" } do
      OpenAI::Client.stub :new, ->(**options) { captured[:options] = options; fake } do
        assert_equal({ "decisions" => [] }, UtilityInference.structured(model: ReplyRecipientResolver::MODEL,
          effort: ReplyRecipientResolver::EFFORT, system: "Route", state: {}, schema: { type: "object" }))
      end
    end
    assert_equal "site-key", captured[:options][:access_token]
    assert_equal false, captured[:options][:log_errors]
    assert_equal "openai/gpt-6-luna", captured[:parameters][:model]
    assert_equal({ effort: "low" }, captured[:parameters][:reasoning])
    assert_equal 2_000, captured[:parameters][:max_tokens]
    assert_equal true, captured[:parameters].dig(:response_format, :json_schema, :strict)
  end

  test "structured malformed output is an error without exposing provider text" do
    fake = Object.new
    fake.define_singleton_method(:chat) { |**| { "choices" => [ { "message" => { "content" => "private provider text" } } ] } }
    Account.stub :system_ai_api_key, "site-key" do
      OpenAI::Client.stub :new, fake do
        error = assert_raises(UtilityInference::InvalidResponse) do
          UtilityInference.structured(model: "example", effort: "low", system: "Route", state: {}, schema: {})
        end
        refute_includes error.message, "private provider text"
      end
    end
  end

  test "a house read with no text keeps its usage and id, so the ledger can see the bill" do
    usage = { "prompt_tokens" => 900, "completion_tokens" => 0, "cost" => 0.0001 }
    client = Object.new
    client.define_singleton_method(:chat) do |parameters:|
      { "id" => "gen-1", "usage" => usage, "choices" => [ { "message" => { "content" => nil }, "finish_reason" => "length" } ] }
    end
    answer = HouseInference::Offering.stub :key, "house-key" do
      OpenAI::Client.stub :new, client do
        UtilityInference.house_read(model: "m", provider: "anthropic", system: "S", user: "U", max_tokens: 10)
      end
    end
    assert_nil answer[:text]
    assert_equal usage, answer[:usage]
    assert_equal "gen-1", answer[:id]
  end

end
