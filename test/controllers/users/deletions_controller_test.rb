require "test_helper"

class Users::DeletionsControllerTest < ActionDispatch::IntegrationTest

  setup do
    @user = users(:user_1)
    post login_path, params: { email_address: @user.email_address, password: "password123" }
    assert_redirected_to root_path
  end

  test "the page says first which accounts must be handed over and which will be left empty" do
    get user_deletion_path

    assert_response :success
    assert_equal "user/deletion", inertia_component
    assert_equal "DELETE", inertia_shared_props["confirmation_word"]
    assert_equal [ "Test Team Account" ], inertia_shared_props["blocking_accounts"].map { |account| account["name"] }
    assert_equal [ "Single User Team", "Test User's Account" ],
      inertia_shared_props["orphaned_accounts"].map { |account| account["name"] }.sort
  end

  test "deleting with the password and DELETE signs the person out for good" do
    memberships(:team_member).update_columns(role: "owner")

    post user_deletion_path, params: { password: "password123", confirmation: "DELETE" }

    assert_redirected_to account_deletion_path
    assert @user.reload.deleted?
    assert AuditLog.exists?(action: "delete_own_account", user: @user)

    get edit_user_path
    assert_redirected_to login_path

    post login_path, params: { email_address: "test@example.com", password: "password123" }
    assert_nil Session.where(user: @user).first
  end

  test "a wrong password is refused and nothing is deleted" do
    memberships(:team_member).update_columns(role: "owner")

    post user_deletion_path, params: { password: "wrong", confirmation: "DELETE" }

    assert_redirected_to user_deletion_path
    assert_includes flash[:errors], "Your password is incorrect."
    assert_not @user.reload.deleted?
  end

  test "the last owner of an account others use is refused" do
    post user_deletion_path, params: { password: "password123", confirmation: "DELETE" }

    assert_redirected_to user_deletion_path
    assert_match(/Transfer ownership first/, flash[:errors].first)
    assert_not @user.reload.deleted?
  end

  test "the public page explains deletion to anyone" do
    reset!
    get account_deletion_path

    assert_response :success
    assert_equal "account-deletion", inertia_component
  end

end
