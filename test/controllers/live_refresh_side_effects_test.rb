require "test_helper"

class LiveRefreshSideEffectsTest < ActionDispatch::IntegrationTest

  setup do
    @account = accounts(:personal_account)
    @agent = agents(:research_assistant)
    @agent.update_columns(runtime: "external")
    Setting.instance.update!(allow_agents: true)
    sign_in users(:user_1)
  end

  test "agent health integration provider and navbar partials never inspect portability" do
    [
      "agent,memories,interactions,interactions_pagination,cost_report",
      "service_connections",
      "provider_subscription,can_manage_provider_subscription",
      "accounts,expired_subscriptions", "room_activity",
      "reply_attention,accounts,expired_subscriptions", "rooms,current_room"
    ].each do |props|
      Agents::Portability::Transport.stub :new, ->(*) { flunk "unrequested portability inspected for #{props}" } do
        get edit_account_agent_path(@account, @agent), headers: partial("agents/edit", props)
        assert_response :success
        assert_not response.parsed_body.fetch("props").key?("portability")
      end
    end
  end

  test "the cost report partial carries what woke the resident" do
    get edit_account_agent_path(@account, @agent), headers: partial("agents/edit", "cost_report")

    assert_response :success
    wake_sources = response.parsed_body.dig("props", "cost_report", "wake_sources")
    assert_equal 7, wake_sources.fetch("window_days")
    assert_includes wake_sources.fetch("rows").pluck("key"), "unknown"
  end

  test "explicit portability partial still evaluates its authorized presentation" do
    Agents::Portability::Export.stub :unavailable_reason, nil do
      transport = Object.new
      calls = 0
      transport.define_singleton_method(:stopped!) { calls += 1 }
      Agents::Portability::Transport.stub :new, transport do
        get edit_account_agent_path(@account, @agent), headers: partial("agents/edit", "portability")
        assert_response :success
        assert_equal true, response.parsed_body.dig("props", "portability", "can_manage")
        assert_equal 1, calls
        assert_not response.parsed_body.fetch("props").key?("agent")
      end
    end
  end

  private

  def partial(component, props)
    {
      "X-Inertia" => "true", "X-Inertia-Version" => ViteRuby.digest,
      "X-Inertia-Partial-Component" => component, "X-Inertia-Partial-Data" => props
    }
  end

end
