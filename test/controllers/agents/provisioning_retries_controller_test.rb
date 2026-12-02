require "test_helper"

class Agents::ProvisioningRetriesControllerTest < ActionDispatch::IntegrationTest

  setup do
    @user = users(:user_1)
    @account = accounts(:personal_account)
    @agent = agents(:research_assistant)
    @agent.update!(
      runtime: "provisioning",
      health_state: "unhealthy",
      birth_committed_at: Time.current,
      provisioning_started_at: 1.hour.ago,
      sandbox_last_error: "Previous attempt failed",
      sandbox_last_error_at: 1.hour.ago,
      uuid: SecureRandom.uuid_v7
    )

    Setting.instance.update!(allow_agents: true)
    post login_path, params: {
      email_address: @user.email_address,
      password: "password123"
    }
  end

  test "retry preserves the committed agent and queues provisioning again" do
    assert_no_difference [ "Agent.count", "ApiKey.count" ] do
      assert_enqueued_with(job: ProvisionAgentJob, args: [ @agent.id ]) do
        post account_agent_provisioning_retry_path(@account, @agent)
      end
    end

    @agent.reload
    assert_equal "provisioning", @agent.runtime
    assert_equal "unknown", @agent.health_state
    assert_nil @agent.sandbox_last_error
    assert_nil @agent.sandbox_last_error_at
    assert_redirected_to onboarding_account_agent_path(@account, @agent)
  end

  test "a resident that is already up is not provisioned again" do
    @agent.update!(runtime: "external", health_state: "healthy", provisioning_started_at: 1.day.ago)

    assert_no_enqueued_jobs(only: ProvisionAgentJob) do
      post account_agent_provisioning_retry_path(@account, @agent)
    end

    assert_redirected_to onboarding_account_agent_path(@account, @agent)
    assert_equal "This resident is not waiting for provisioning", flash[:alert]
    @agent.reload
    assert_equal "healthy", @agent.health_state
    assert_in_delta 1.day.ago.to_f, @agent.provisioning_started_at.to_f, 5
  end

end
