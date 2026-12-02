require "test_helper"

class Users::PasswordsControllerTest < ActionDispatch::IntegrationTest

  setup do
    @user = users(:user_1)
    post login_path, params: {
      email_address: @user.email_address,
      password: "password123"
    }
    assert_redirected_to root_path
  end

  test "GET edit renders password edit page" do
    get edit_user_password_path
    assert_response :success
    assert_equal "user/edit_password", inertia_component
  end

  test "PATCH update with valid current password updates password" do
    patch user_password_path, params: {
      current_password: "password123",
      password: "newpassword123",
      password_confirmation: "newpassword123"
    }

    assert_redirected_to edit_user_path
    @user.reload
    assert @user.authenticate("newpassword123")
    assert flash[:success].present?
  end

  test "PATCH update with invalid current password shows error" do
    patch user_password_path, params: {
      current_password: "wrongpassword",
      password: "newpassword123",
      password_confirmation: "newpassword123"
    }

    assert_redirected_to edit_user_password_path
    assert flash[:errors].present?
    assert flash[:errors].include?("Current password is incorrect")
  end

  test "PATCH update with mismatched confirmation shows error" do
    patch user_password_path, params: {
      current_password: "password123",
      password: "newpassword123",
      password_confirmation: "different"
    }

    assert_redirected_to edit_user_password_path
    assert flash[:errors].present?
  end

  test "requires authentication" do
    delete logout_path

    get edit_user_password_path
    assert_redirected_to login_path

    patch user_password_path
    assert_redirected_to login_path
  end

  test "guessing the current password stops after ten tries" do
    RateLimitStore.override = ActiveSupport::Cache::MemoryStore.new
    10.times do
      patch user_password_path, params: { current_password: "wrong", password: "newpassword123", password_confirmation: "newpassword123" }
    end
    patch user_password_path, params: { current_password: "password123", password: "newpassword123", password_confirmation: "newpassword123" }
    assert_redirected_to edit_user_password_path
    assert_equal [ "Too many tries. Try again later." ], flash[:errors]
    refute @user.reload.authenticate("newpassword123")
  ensure
    RateLimitStore.override = nil
  end

  test "changing the password keeps this browser and ends the others" do
    this_browser = @user.sessions.order(:id).last
    other_browser = @user.sessions.create!
    client = Doorkeeper::Application.create!(name: "App", uid: "change-#{SecureRandom.hex(4)}",
      redirect_uri: "https://souls.house/cb", scopes: "chat", confidential: false)
    phone = AppSession.create!(user: @user, oauth_application: client)

    patch user_password_path, params: { current_password: "password123", password: "newpassword123", password_confirmation: "newpassword123" }

    assert_redirected_to edit_user_path
    assert_equal [ this_browser ], @user.sessions.reload.to_a
    refute Session.exists?(other_browser.id)
    assert phone.reload.revoked?
    get edit_user_password_path
    assert_response :success
  end

  test "a wrong current password ends nothing" do
    other_browser = @user.sessions.create!
    patch user_password_path, params: { current_password: "wrong", password: "newpassword123", password_confirmation: "newpassword123" }
    assert Session.exists?(other_browser.id)
  end

end
