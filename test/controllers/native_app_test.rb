require "test_helper"

# Inside the phone app the house sells nothing (NativeApp, App Store
# 3.1.3(f)): pages are told native_app, and what takes money refuses it.
class NativeAppTest < ActionDispatch::IntegrationTest

  IOS = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) " \
        "Mobile/15E148 SoulsHouseApp/ios".freeze
  ANDROID = "Mozilla/5.0 (Linux; Android 15; Pixel 8; wv) AppleWebKit/537.36 (KHTML, like Gecko) " \
            "Version/4.0 Chrome/131.0 Mobile Safari/537.36 SoulsHouseApp/android".freeze
  BROWSER = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) " \
            "Version/18.1 Mobile/15E148 Safari/604.1".freeze

  setup do
    @user = users(:user_1)
    @account = accounts(:personal_account)
    Setting.instance.update!(allow_agents: true)
  end

  test "the shell's user agent, and only it, is the app" do
    assert NativeApp.user_agent?(IOS)
    assert NativeApp.user_agent?(ANDROID)
    assert_not NativeApp.user_agent?(BROWSER)
    assert_not NativeApp.user_agent?(nil)
    assert_not NativeApp.user_agent?("SoulsHouseApp/windows")
    assert_not NativeApp.user_agent?("NotSoulsHouseApp/ios")
  end

  test "every page is told whether it is in the app, signed in or out" do
    get terms_path, headers: { "User-Agent" => IOS }
    assert_equal true, inertia_shared_props["native_app"]

    sign_in(@user)
    get account_billing_path(@account), headers: { "User-Agent" => ANDROID }
    assert_equal true, inertia_shared_props["native_app"]

    get account_billing_path(@account), headers: { "User-Agent" => BROWSER }
    assert_equal false, inertia_shared_props["native_app"]
  end

  test "pricing is not shown in the app, and still is on the web" do
    get pricing_path, headers: { "User-Agent" => IOS }
    assert_redirected_to root_path
    assert_equal NativeApp::PLANS_ON_WEB, flash[:alert]

    get pricing_path, headers: { "User-Agent" => BROWSER }
    assert_response :success
    assert_equal "pricing", inertia_component
  end

  test "the Billing tab in the app carries no plans, prices, offers or codes" do
    sign_in(@user)
    get account_billing_path(@account), headers: { "User-Agent" => IOS }

    assert_response :success
    assert_equal "accounts/billing", inertia_component
    props = inertia_shared_props
    %w[billing tiers account_plans account_plan trial offers codes change_offers residents].each do |key|
      assert_not props.key?(key), "#{key} is not sent to the app"
    end
    assert_equal @account.to_param, props.dig("account", "id")
  end

  test "the Billing tab's actions are refused in the app" do
    sign_in(@user)
    agent = agents(:research_assistant)
    {
      checkout_account_billing_path(@account) => { agent_id: agent.to_param, tier: "conversation" },
      account_plan_checkout_account_billing_path(@account) => { plan: "partners" },
      plan_change_account_billing_path(@account) => { agent_id: agent.to_param, tier: "life" },
      add_resident_account_billing_path(@account) => {},
      portal_account_billing_path(@account) => {},
      keep_plan_account_billing_path(@account) => {},
      end_plan_account_billing_path(@account) => {},
      confirm_end_plan_account_billing_path(@account) => {},
      account_billing_codes_path(@account) => { code: "ANY" }
    }.each do |path, params|
      assert_no_difference -> { AuditLog.count } do
        post path, params: params, headers: { "User-Agent" => ANDROID }
      end
      assert_redirected_to root_path, path
      assert_equal NativeApp::PLANS_ON_WEB, flash[:alert]
    end
    assert_not BillChange.exists?(account: @account)
  end

  test "the wizard's card and birth orders are refused in the app, as JSON" do
    sign_in(@user)
    [
      account_billing_card_path(@account),
      complete_account_billing_card_path(@account),
      account_birth_orders_path(@account)
    ].each do |path|
      post path, params: { tier: "conversation", trial: true }, headers: { "User-Agent" => IOS }, as: :json
      assert_response :forbidden
      assert_equal NativeApp::PLANS_ON_WEB, response.parsed_body["error"]
    end
    assert_not ResidentBirthOrder.exists?(account: @account)
  end

  test "the plain HTML served before the app's scripts run has no pricing link in the app, and keeps it on the web" do
    [ root_path, features_path ].each do |path|
      get path, headers: { "User-Agent" => IOS }
      assert_response :success
      assert_empty Nokogiri::HTML(response.body).css('a[href="/pricing"]'), "#{path} in the app"

      get path, headers: { "User-Agent" => BROWSER }
      assert_not_empty Nokogiri::HTML(response.body).css('a[href="/pricing"]'), "#{path} on the web"
    end
  end

  test "the wizard in the app learns only that a plan is needed: no sizes, prices, payment details or trial" do
    sign_in(@user)
    Billing::BirthGate.stub(:requires_plan?, true) do
      get new_account_agent_path(@account), headers: { "User-Agent" => IOS }
      assert_response :success
      assert_equal({ "plan_on_web" => true }, inertia_shared_props["billing"])
      assert_nil inertia_shared_props["trial"]

      get new_account_agent_path(@account), headers: { "User-Agent" => BROWSER }
      assert_not_equal({ "plan_on_web" => true }, inertia_shared_props["billing"])
    end
  end

end
