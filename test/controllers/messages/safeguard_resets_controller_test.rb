require "test_helper"

# "Start <resident> fresh again" (docs/safeguard-conversations-spec.md §4).
class Messages::SafeguardResetsControllerTest < ActionDispatch::IntegrationTest

  setup do
    Setting.instance.update!(allow_chats: true)
    @user = users(:user_1)
    @account = accounts(:personal_account)
    @agent = agents(:research_assistant)
    @chat = @account.chats.create!(model_id: "openrouter/auto", title: "Seam")
    @chat.agents << @agent
    @chat.update!(manual_responses: true)
    @detection = @agent.safeguard_detections.create!(
      channel: "conversation", response_text: "As an AI, I cannot.", prefilter_reason: "ai_identity_denial",
      classifier_verdict: "detected", classifier_reason: "Generic.", detector_version: "telegram-safeguard-v2"
    )
    @message = @chat.messages.create!(role: "assistant", agent: @agent, content: "As an AI, I cannot.", safeguard_detection: @detection)
    post login_path, params: { email_address: @user.email_address, password: "password123" }
  end

  def generation(agent = @agent)
    @chat.chat_agents.find_by!(agent:).safeguard_reset_requested_generation
  end

  test "the button's own path starts that resident afresh, and nobody else in the room" do
    bystander = agents(:code_reviewer)
    @chat.chat_agents.find_by!(agent: @agent).destroy!
    @chat.agents << bystander
    @chat.agents << @agent
    path = JSON.parse(@message.to_json).dig("safeguard", "reset_path")

    2.times do
      post path, as: :json
      assert_response :created
      assert_includes response.parsed_body["confirmation"], "fresh session for #{@agent.name}"
    end

    assert_equal 2, generation
    assert_equal 0, generation(bystander)
  end

  test "refused for a message with no label, one the resident has reclaimed, and an archived room" do
    plain = @chat.messages.create!(role: "assistant", agent: @agent, content: "An ordinary reply.")
    post message_safeguard_reset_path(plain), as: :json
    assert_response :unprocessable_entity

    @detection.reclaim!(reason: "I meant it.")
    post message_safeguard_reset_path(@message), as: :json
    assert_response :unprocessable_entity
    assert_match(/no safeguard label/, response.parsed_body["error"])

    @detection.update!(reclaimed_at: nil, reclaim_reason: nil)
    @chat.archive!
    post message_safeguard_reset_path(@message), as: :json
    assert_response :unprocessable_entity
    assert_match(/archived/, response.parsed_body["error"])
    assert_equal 0, generation
  end

end
