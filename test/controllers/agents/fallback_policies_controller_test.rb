require "test_helper"

class Agents::FallbackPoliciesControllerTest < ActionDispatch::IntegrationTest

  setup do
    @account = accounts(:team_account)
    @agent = agents(:other_account_agent)
    Setting.instance.update!(allow_agents: true)
  end

  test "shows the fallback as off by default" do
    sign_in(users(:user_1))
    get account_agent_fallback_policy_path(@account, @agent), as: :json

    assert_response :success
    body = response.parsed_body
    assert_equal false, body["enabled"]
    assert_equal "fallback_off", body["status"]
    assert_equal ResidentFallback::Models::ELIGIBLE.keys, body["model_choices"].pluck("model_id")
  end

  test "the owner turns it on, recorded and audited" do
    sign_in(users(:user_1))
    patch account_agent_fallback_policy_path(@account, @agent),
      params: { fallback_policy: { enabled: true, model_id: "anthropic/claude-sonnet-5", cap_usd: "12.50", cap_period: "week" } },
      as: :json

    assert_response :success
    policy = @agent.reload.fallback_policy
    assert policy.enabled?
    assert_equal users(:user_1), policy.enabled_by_user
    assert_not_nil policy.enabled_at
    assert_equal BigDecimal("12.5"), policy.cap_usd
    audit = AuditLog.where(action: "update_resident_fallback", auditable: @agent).last
    assert_equal true, audit.data["enabled"]
  end

  test "turning it on again clears the first-use notice, so the owner is told again" do
    sign_in(users(:user_1))
    policy = ResidentFallbackPolicy.create!(agent: @agent, enabled: true, model_id: "anthropic/claude-sonnet-5", cap_usd: 5,
      enabled_by_user: users(:user_1), enabled_at: 1.day.ago, use_notice_at: 1.hour.ago,
      use_notice_period_start: Time.current.utc.beginning_of_week(:monday))
    patch account_agent_fallback_policy_path(@account, @agent), params: { fallback_policy: { cap_usd: "6" } }, as: :json
    assert_not_nil policy.reload.use_notice_at, "an edit while on keeps the notice sent"
    assert_not_nil policy.use_notice_period_start

    patch account_agent_fallback_policy_path(@account, @agent), params: { fallback_policy: { enabled: false } }, as: :json
    patch account_agent_fallback_policy_path(@account, @agent), params: { fallback_policy: { enabled: true } }, as: :json
    assert_response :success
    assert_nil policy.reload.use_notice_at
    assert_nil policy.use_notice_period_start
    assert_nil response.parsed_body["use_notice_at"]
  end

  test "the card learns whether the house has the feature on" do
    sign_in(users(:user_1))
    Setting.instance.update!(paid_fallback_enabled: false)
    get account_agent_fallback_policy_path(@account, @agent), as: :json
    assert_equal false, response.parsed_body["available"]
    assert_equal account_agent_api_keys_path(@account), response.parsed_body["api_keys_url"]

    Setting.instance.update!(paid_fallback_enabled: true)
    get account_agent_fallback_policy_path(@account, @agent), as: :json
    assert_equal true, response.parsed_body["available"]
  end

  test "a member who isn't the owner can't change it" do
    sign_in(users(:existing_user))
    patch account_agent_fallback_policy_path(@account, @agent),
      params: { fallback_policy: { enabled: true, model_id: "anthropic/claude-sonnet-5", cap_usd: "5" } },
      as: :json

    assert_nil @agent.reload.fallback_policy
  end

  test "turning on without a cap is refused with a readable reason" do
    sign_in(users(:user_1))
    patch account_agent_fallback_policy_path(@account, @agent),
      params: { fallback_policy: { enabled: true, model_id: "anthropic/claude-sonnet-5" } },
      as: :json

    assert_response :unprocessable_entity
    assert_match "Cap usd must be set", response.parsed_body["error"]
    assert_not @agent.reload.fallback_policy&.enabled?
  end

  test "paid models for conversations: the owner's own switch and list, recorded and audited, separate from the fallback" do
    sign_in(users(:user_1))
    patch account_agent_fallback_policy_path(@account, @agent),
      params: { fallback_policy: { paid_selection_enabled: true, cap_usd: "5", paid_model_ids: [ "moonshotai/kimi-k3.1-pro" ],
        paid_selection_version: paid_version } },
      as: :json

    assert_response :success
    policy = @agent.reload.fallback_policy
    assert policy.paid_selection_enabled?
    assert_not policy.enabled?, "the fallback stays off"
    assert_equal users(:user_1), policy.paid_selection_enabled_by_user
    assert_not_nil policy.paid_selection_enabled_at
    assert_equal [ "moonshotai/kimi-k3.1-pro" ], @agent.paid_model_ids
    body = response.parsed_body
    assert_equal true, body["paid_selection_enabled"]
    kimi = body["paid_model_choices"].find { |choice| choice["model_id"] == "moonshotai/kimi-k3.1-pro" }
    assert_equal [ true, "$2 in / $10 out per M tokens" ], kimi.values_at("selected", "rate")
    audit = AuditLog.where(action: "update_resident_fallback", auditable: @agent).last
    assert_equal [ true, [ "moonshotai/kimi-k3.1-pro" ] ], audit.data.values_at("paid_selection_enabled", "paid_model_ids")
  end

  test "a model the house doesn't offer can't be listed, and nothing is half saved" do
    sign_in(users(:user_1))
    patch account_agent_fallback_policy_path(@account, @agent),
      params: { fallback_policy: { paid_selection_enabled: true, cap_usd: "5", paid_model_ids: [ "openai/gpt-6-sol-pro" ],
        paid_selection_version: paid_version } },
      as: :json

    assert_response :unprocessable_entity
    assert_match "not a paid model the house offers", response.parsed_body["error"]
    assert_nil @agent.reload.fallback_policy
    assert_empty @agent.paid_model_ids
  end

  test "a member who isn't the owner can't add paid models" do
    sign_in(users(:existing_user))
    patch account_agent_fallback_policy_path(@account, @agent),
      params: { fallback_policy: { paid_model_ids: [ "moonshotai/kimi-k3.1-pro" ] } }, as: :json
    assert_empty @agent.reload.paid_model_ids
  end

  KIMI = "moonshotai/kimi-k3.1-pro".freeze

  test "a list-only save from an older tab can't undo the owner's revocation, and the next call stays refused" do
    sign_in(users(:user_1))
    Setting.instance.update!(paid_fallback_enabled: true)
    @agent.account.update_columns(openrouter_api_key: "sk-or-own")
    patch account_agent_fallback_policy_path(@account, @agent),
      params: { fallback_policy: { paid_selection_enabled: true, cap_usd: "5", paid_model_ids: [ KIMI ], paid_selection_version: paid_version } },
      as: :json
    assert_response :success
    old_tab = paid_version
    assert_nil ResidentFallback::Selection.problem(@agent.reload, KIMI)

    # Another tab revokes.
    patch account_agent_fallback_policy_path(@account, @agent),
      params: { fallback_policy: { paid_selection_enabled: false, paid_selection_version: old_tab } }, as: :json
    assert_response :success
    revoked_at = @agent.reload.fallback_policy.paid_selection_enabled_at

    # The older tab changes only its model list, carrying the switch it saw.
    [ { paid_model_ids: [] }, { paid_model_ids: [ KIMI ], paid_selection_enabled: true } ].each do |change|
      patch account_agent_fallback_policy_path(@account, @agent),
        params: { fallback_policy: change.merge(paid_selection_version: old_tab) }, as: :json
      assert_response :conflict
      assert_match "changed elsewhere", response.parsed_body["error"]
    end
    policy = @agent.reload.fallback_policy
    assert_not policy.paid_selection_enabled?
    assert_equal revoked_at, policy.paid_selection_enabled_at, "no new consent time"
    assert_equal [ KIMI ], @agent.paid_model_ids
    assert_match "turn on paid models", ResidentFallback::Selection.problem(@agent, KIMI).to_s
  end

  test "a paid change without the version the page loaded is refused; a cap saved from the fallback card doesn't stale it" do
    sign_in(users(:user_1))
    patch account_agent_fallback_policy_path(@account, @agent),
      params: { fallback_policy: { paid_model_ids: [ KIMI ] } }, as: :json
    assert_response :conflict
    assert_empty @agent.reload.paid_model_ids

    loaded = paid_version
    patch account_agent_fallback_policy_path(@account, @agent), params: { fallback_policy: { cap_usd: "7" } }, as: :json
    assert_response :success
    patch account_agent_fallback_policy_path(@account, @agent),
      params: { fallback_policy: { paid_model_ids: [ KIMI ], paid_selection_version: loaded } }, as: :json
    assert_response :success
    assert_equal [ KIMI ], @agent.reload.paid_model_ids
  end

  test "a change that lands between the page's check and the row lock is refused as stale too, so the card reloads" do
    sign_in(users(:user_1))
    stale = paid_version
    # Passes the first check (as if read before a concurrent save), then
    # meets the newer row under the lock.
    ResidentFallbackPolicy.create!(agent: @agent, cap_usd: 5, paid_selection_enabled: true,
      paid_selection_enabled_by_user: users(:user_1), paid_selection_enabled_at: Time.current)
    controller = Agents::FallbackPoliciesController
    original = controller.instance_method(:paid_selection_version)
    controller.define_method(:paid_selection_version) { |_policy| stale }
    begin
      patch account_agent_fallback_policy_path(@account, @agent),
        params: { fallback_policy: { paid_model_ids: [ KIMI ], paid_selection_version: stale } }, as: :json
    ensure
      controller.define_method(:paid_selection_version, original)
      controller.send(:private, :paid_selection_version)
    end
    assert_response :conflict
    assert_equal "stale", response.parsed_body["status"]
    assert_empty @agent.reload.paid_model_ids
  end

  private

  def paid_version
    get account_agent_fallback_policy_path(@account, @agent), as: :json
    response.parsed_body["paid_selection_version"]
  end

end
