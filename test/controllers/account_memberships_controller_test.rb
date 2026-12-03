require "test_helper"

class AccountMembershipsControllerTest < ActionDispatch::IntegrationTest

  setup do
    @owner = users(:user_1)
    @member = users(:existing_user)
    @team = accounts(:team_account)
  end

  test "confirmed non-last-owner can leave team account and lands on remaining account" do
    @member.update_column(:default_account_id, @team.id)
    sign_in @member

    assert_difference -> { @team.memberships.count }, -1 do
      delete account_membership_path(@team)
    end

    remaining = @member.reload.default_account
    assert remaining.present?
    assert_redirected_to account_chats_path(remaining)

    get account_users_path(@team)
    assert_response :not_found
  end

  test "last owner cannot leave account" do
    sign_in @owner
    assert_no_difference -> { @team.memberships.count } do
      delete account_membership_path(@team)
    end

    assert_redirected_to account_users_path(@team)
    assert_match(/last owner/i, flash[:alert])
  end

  test "leaving last remaining account lands on zero-account screen and fresh sign-in lands there too" do
    solo_user = User.create!(
      email_address: "solo-leaver@example.com",
      password: "Password123!",
      email_confirmed_at: Time.current,
      skip_initial_personal_account: true
    )
    @team.add_user!(solo_user, role: "member", skip_confirmation: true)

    sign_in solo_user
    delete account_membership_path(@team)
    assert_redirected_to no_account_path

    get no_account_path
    assert_response :success

    # Stale account URL returns 404.
    get account_users_path(@team)
    assert_response :not_found

    # Fresh sign-in with zero accounts lands on no_account_path.
    delete logout_path
    post login_path, params: { email_address: solo_user.email_address, password: "Password123!" }
    assert_redirected_to no_account_url
  end

  test "owner can change confirmed member role, non-owner cannot, and last owner cannot be demoted" do
    member_record = memberships(:team_member)
    owner_record = memberships(:team_account_owner)

    # Non-owner refused.
    sign_in @member
    patch account_member_path(@team, member_record), params: { role: "owner" }
    assert_redirected_to account_path(@team)
    assert_equal "member", member_record.reload.role

    # Owner promotes member to owner.
    sign_in @owner
    patch account_member_path(@team, member_record), params: { role: "owner" }
    assert_redirected_to account_users_path(@team)
    assert_equal "owner", member_record.reload.role

    # Demote back to member succeeds while @owner is still owner.
    patch account_member_path(@team, member_record), params: { role: "member" }
    assert_equal "member", member_record.reload.role

    # Last owner cannot demote themselves.
    patch account_member_path(@team, owner_record), params: { role: "admin" }
    assert_redirected_to account_users_path(@team)
    assert_match(/Cannot demote the last owner/, flash[:alert])
    assert_equal "owner", owner_record.reload.role
  end

end
