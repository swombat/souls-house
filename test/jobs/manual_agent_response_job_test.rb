require "test_helper"
require "webmock/minitest"

class ManualAgentResponseJobTest < ActiveJob::TestCase

  setup do
    @agent = agents(:research_assistant)
    @chat = @agent.account.chats.create!(title: "Harness chat", manual_responses: true, agents: [ @agent ])
    @agent.update!(
      runtime: "external", uuid: SecureRandom.uuid_v7, endpoint_url: "https://agent.example.com",
      trigger_bearer_token: "tr_valid", health_state: "healthy", consecutive_health_failures: 0
    )
  end

  test "external agent receives a trigger instead of local inference" do
    trigger = stub_request(:post, "https://agent.example.com/trigger")
      .with(headers: { "Authorization" => "Bearer tr_valid" }, body: /Initiation reason: A commitment is due\./)
      .to_return(status: 200, body: { status: "accepted" }.to_json)

    assert_no_difference "Message.count" do
      ManualAgentResponseJob.perform_now(@chat, @agent, initiation_reason: "A commitment is due.")
    end
    assert_requested trigger
  end

  test "offline external agent retains unreachable feedback" do
    @agent.update!(runtime: "offline", health_state: "unhealthy", consecutive_health_failures: 6)
    assert_difference "Message.count", 1 do
      ManualAgentResponseJob.perform_now(@chat, @agent)
    end
    assert_equal @agent, @chat.messages.last.agent
    assert_includes @chat.messages.last.content, "currently unreachable"
  end

  test "a conversation that closed, left resident requests or lost the resident never dispatches" do
    closings = { "archived" => -> { @chat.archive! },
                 "no longer on request" => -> { @chat.update!(manual_responses: false) },
                 "resident removed" => -> { @chat.chat_agents.delete_all } }
    closings.each do |how, close|
      @chat.unarchive! if @chat.archived?
      @chat.update!(manual_responses: true)
      run = AgentRuntimeInteraction.reserve!(agent: @agent, chat: @chat)
      close.call
      ExternalAgentResponseRequest.stub(:new, ->(**) { flunk "must not dispatch: #{how}" }) do
        ManualAgentResponseJob.perform_now(@chat, @agent)
        ManualAgentResponseJob.perform_now(@chat, @agent, runtime_interaction_id: run.id)
      end
      assert_equal "cancelled", run.reload.execution_state, "#{how}: the waiting run is let go"
    end
  end

  test "a resident switched off after its wake was queued lets the waiting run go, never one already sent" do
    waiting = AgentRuntimeInteraction.reserve!(agent: @agent, chat: @chat)
    @agent.update_column(:active, false)
    ManualAgentResponseJob.perform_now(@chat, @agent, runtime_interaction_id: waiting.id)
    assert_equal "cancelled", waiting.reload.execution_state

    @agent.update_column(:active, true)
    sent = AgentRuntimeInteraction.reserve!(agent: @agent, chat: @chat)
    assert sent.claim_dispatch!
    @agent.update_column(:active, false)
    ManualAgentResponseJob.perform_now(@chat, @agent, runtime_interaction_id: sent.id)
    assert_nil sent.reload.finished_at
  end

end
