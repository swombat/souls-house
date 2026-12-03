require "test_helper"

class Api::V1::Accounts::MembershipAndRolesTest < ActionDispatch::IntegrationTest

  setup do
    @owner = users(:user_1)
    @member = users(:existing_user)
    @team = accounts(:team_account)
    @owner_key = ApiKey.generate_for(@owner, name: "Owner Key", account: @team)
    @member_key = ApiKey.generate_for(@member, name: "Member Key", account: @team)
  end

  test "owner can update member role via API and cannot demote last owner" do
    membership = memberships(:team_member)
    owner_membership = memberships(:team_account_owner)

    patch "/api/v1/account/members/#{membership.to_param}",
          params: { role: "owner" },
          headers: { "Authorization" => "Bearer #{@owner_key.raw_token}" },
          as: :json
    assert_response :success
    assert_equal "owner", response.parsed_body.dig("member", "role")
    assert_equal "owner", membership.reload.role

    patch "/api/v1/account/members/#{membership.to_param}",
          params: { role: "member" },
          headers: { "Authorization" => "Bearer #{@owner_key.raw_token}" },
          as: :json
    assert_response :success
    assert_equal "member", membership.reload.role

    patch "/api/v1/account/members/#{owner_membership.to_param}",
          params: { role: "admin" },
          headers: { "Authorization" => "Bearer #{@owner_key.raw_token}" },
          as: :json
    assert_response :unprocessable_entity
    assert_match(/Cannot demote the last owner/, response.parsed_body["error"])
  end

  test "member can leave account via API and human API key is revoked immediately" do
    delete "/api/v1/account/membership",
           headers: { "Authorization" => "Bearer #{@member_key.raw_token}" },
           as: :json
    assert_response :success
    assert_not @team.reload.accessible_by?(@member)

    get "/api/v1/account",
        headers: { "Authorization" => "Bearer #{@member_key.raw_token}" }
    assert_response :not_found

    # Rejoining the account must not revive the departed key's account access.
    @team.add_user!(@member, role: "member", skip_confirmation: true)
    get "/api/v1/account",
        headers: { "Authorization" => "Bearer #{@member_key.raw_token}" }
    assert_response :not_found
  end

  test "last owner cannot leave account via API" do
    delete "/api/v1/account/membership",
           headers: { "Authorization" => "Bearer #{@owner_key.raw_token}" },
           as: :json
    assert_response :unprocessable_entity
    assert_match(/last owner/i, response.parsed_body["error"])
  end

end
