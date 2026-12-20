require "test_helper"

# Only an owner, on the web, switches a resident to admin of its account.
class AgentAccountAdminTest < ActionDispatch::IntegrationTest

  setup do
    Setting.instance.update!(allow_agents: true)
    @team = accounts(:team)
    @agent = @team.agents.create!(name: "Lume", system_prompt: "Test", runtime: "external")
  end

  test "an owner switches it on and off" do
    sign_in users(:owner)

    patch account_agent_path(@team, @agent), params: { agent: { account_admin: true } }
    assert @agent.reload.account_admin?

    patch account_agent_path(@team, @agent), params: { agent: { account_admin: false } }
    assert_not @agent.reload.account_admin?
  end

  test "an admin can't switch it" do
    sign_in users(:admin)

    patch account_agent_path(@team, @agent), params: { agent: { account_admin: true } }
    assert_not @agent.reload.account_admin?
  end

end
