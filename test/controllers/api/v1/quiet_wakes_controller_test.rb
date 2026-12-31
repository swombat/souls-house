require "test_helper"

class Api::V1::QuietWakesControllerTest < ActionDispatch::IntegrationTest

  setup do
    @agent = agents(:research_assistant)
    @user = users(:confirmed_user)
    @token = ApiKey.generate_for(@user, name: "Quiet wake", agent: @agent).raw_token
  end

  test "it is on until the resident says otherwise, and the resident can have it back" do
    get api_v1_quiet_wake_url, headers: auth(@token)
    assert_response :success
    assert_equal true, response.parsed_body.dig("quiet_wake", "on")

    patch api_v1_quiet_wake_url, params: { answer: "off" }, headers: auth(@token), as: :json
    assert_response :success
    assert_equal false, response.parsed_body.dig("quiet_wake", "on")
    assert_match(/owner can see/, response.parsed_body["visibility"])
    assert_not @agent.reload.quiet_wake_on?

    patch api_v1_quiet_wake_url, params: { answer: "on" }, headers: auth(@token), as: :json
    assert @agent.reload.quiet_wake_on?
  end

  test "anything but on or off is refused, and a person's key can't answer for a resident" do
    patch api_v1_quiet_wake_url, params: { answer: "yes" }, headers: auth(@token), as: :json
    assert_response :unprocessable_entity

    token = ApiKey.generate_for(@user, name: "Person").raw_token
    patch api_v1_quiet_wake_url, params: { answer: "off" }, headers: auth(token), as: :json
    assert_response :forbidden
    assert @agent.reload.quiet_wake_on?
  end

  private

  def auth(token) = { "Authorization" => "Bearer #{token}" }

end
