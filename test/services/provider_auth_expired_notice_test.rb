require "test_helper"

class ProviderAuthExpiredNoticeTest < ActiveSupport::TestCase

  setup do
    @user = users(:user_1)
    @account = @user.personal_account
    @agent = @account.agents.create!(name: "Reed", system_prompt: "Test", runtime: "external")
    @other_agent = @account.agents.create!(name: "Lume", system_prompt: "Test", runtime: "external")
    @chat = @account.chats.create!(title: "Notices", manual_responses: true, agents: [ @agent, @other_agent ])
  end

  test "posts one plain system notice with no Settings link and owner reconnect wording" do
    notice = ProviderAuthExpiredNotice.post!(chat: @chat, agent: @agent)

    assert_equal "system", notice.role
    assert_nil notice.agent_id
    assert_nil notice.notice_link
    assert_equal "Reed couldn't respond: its provider sign-in has expired. An owner of Reed's account can reconnect the sign-in in the resident's Settings.",
      notice.content
    assert_not_includes notice.content, "/agents/"
  end

  test "dedupes across two different human sends while the same sign-in is expired" do
    @chat.messages.create!(role: "user", user: @user, content: "First hello")
    first = ProviderAuthExpiredNotice.post!(chat: @chat, agent: @agent)
    assert first.persisted?

    @chat.messages.create!(role: "user", user: @user, content: "Second different message")
    assert_no_difference -> { @chat.messages.where(role: "system").count } do
      assert_nil ProviderAuthExpiredNotice.post!(chat: @chat, agent: @agent)
    end
  end

  test "a different resident's notice does not suppress this resident's notice" do
    first = ProviderAuthExpiredNotice.post!(chat: @chat, agent: @other_agent)
    assert first.persisted?

    second = ProviderAuthExpiredNotice.post!(chat: @chat, agent: @agent)
    assert second.persisted?
    assert_includes first.content, "Lume couldn't respond"
    assert_includes second.content, "Reed couldn't respond"
  end

  test "posts again after the resident replies and stays quiet on the next unanswered send" do
    first = ProviderAuthExpiredNotice.post!(chat: @chat, agent: @agent)
    assert first.persisted?

    @chat.messages.create!(role: "assistant", agent: @agent, content: "I'm back")
    second = ProviderAuthExpiredNotice.post!(chat: @chat, agent: @agent)
    assert second.persisted?
    assert_not_equal first.id, second.id

    @chat.messages.create!(role: "user", user: @user, content: "Still expired?")
    assert_no_difference -> { @chat.messages.where(role: "system").count } do
      assert_nil ProviderAuthExpiredNotice.post!(chat: @chat, agent: @agent)
    end
  end

  test "re-arms in room A when the sign-in is reconnected and expires again without any run in room A" do
    @agent.update!(
      provider_auth_modes: { "openai" => "oauth_account" },
      provider_connections: { "openai" => { "status" => "connected", "email" => "owner@example.com" } }
    )
    @agent.mark_provider_connection_status!("openai", "expired")
    first = ProviderAuthExpiredNotice.post!(chat: @chat, agent: @agent)
    assert first.persisted?

    # Reconnect and expire again later, with zero runs or replies in @chat.
    @agent.observe_provider_connected!("openai", email: "owner@example.com", plan: "Plus")
    travel 1.minute do
      @agent.mark_provider_connection_status!("openai", "expired")
      @chat.messages.create!(role: "user", user: @user, content: "Checking in after reconnect")
      second = ProviderAuthExpiredNotice.post!(chat: @chat, agent: @agent)
      assert second.persisted?
      assert_not_equal first.id, second.id

      @chat.messages.create!(role: "user", user: @user, content: "Second try in room A")
      assert_no_difference -> { @chat.messages.where(role: "system").count } do
        assert_nil ProviderAuthExpiredNotice.post!(chat: @chat, agent: @agent)
      end
    end
  end

  test "queued ResidentTurnCompletion auth_expired posts a system notice, links the run, and marks expired" do
    @agent.update!(
      provider_auth_modes: { "openai" => "oauth_account" },
      provider_connections: { "openai" => { "status" => "connected", "email" => "owner@example.com" } }
    )
    interaction = AgentRuntimeInteraction.create!(
      agent: @agent, chat: @chat, trigger_kind: "conversation", requested_by: "souls.house",
      session_id: "s", started_at: Time.current, run_id: SecureRandom.uuid,
      execution_state: "failed", finished_at: Time.current,
      provider: "openai", provider_auth_mode: "oauth_account",
      response_body: { "status" => "error", "error_kind" => "auth_expired" }
    )
    turn = Struct.new(:agent, :agent_runtime_interaction, :payload).new(
      @agent, interaction, { provider: "openai" }.to_json
    )
    completion = ResidentTurnCompletion.new(turn, { "body" => { "error_kind" => "auth_expired" } })

    assert_difference -> { @chat.messages.where(role: "system").count }, 1 do
      assert_no_difference -> { @chat.messages.where(role: "assistant").count } do
        completion.send(:surface_provider_failure, {})
      end
    end

    notice = @chat.messages.where(role: "system").order(:id).last
    assert_nil notice.agent_id
    assert_nil notice.notice_link
    assert_equal notice.id, interaction.reload.failure_notice_message_id
    assert_equal "expired", @agent.reload.provider_connection("openai")["status"]
  end

end
