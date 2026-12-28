require "test_helper"

class ConversationLinksControllerTest < ActionDispatch::IntegrationTest

  setup do
    @user = users(:user_1)
    sign_in @user
    @chat = accounts(:personal_account).chats.create!(title: "What gets built today", model_id: "openrouter/auto")
  end

  test "each short form forwards to the page in the conversation's account" do
    %w[conversations chats c].each do |prefix|
      get "/#{prefix}/#{@chat.to_param}"
      assert_redirected_to account_chat_path(accounts(:personal_account), @chat)
    end
  end

  test "a conversation in another of the reader's accounts forwards there" do
    elsewhere = accounts(:team_account).chats.create!(model_id: "openrouter/auto")

    get "/conversations/#{elsewhere.to_param}"
    assert_redirected_to account_chat_path(accounts(:team_account), elsewhere)
  end

  test "a conversation in an account the reader isn't in is not found" do
    outsider = users(:existing_user)
    assert_not_includes outsider.confirmed_accounts, accounts(:personal_account)
    assert_not outsider.site_admin
    sign_in outsider

    get "/conversations/#{@chat.to_param}"
    assert_response :not_found
  end

  test "a site admin is forwarded into any account, as on the page itself" do
    admin = users(:site_admin_user)
    assert_not_includes admin.confirmed_accounts, accounts(:personal_account)
    sign_in admin

    get "/conversations/#{@chat.to_param}"
    assert_redirected_to account_chat_path(accounts(:personal_account), @chat)
  end

  test "a private conversation the reader is outside is not found, even for a site admin" do
    @chat.update_column(:private, true)

    [ @user, users(:site_admin_user) ].each do |reader|
      sign_in reader
      get "/conversations/#{@chat.to_param}"
      assert_response :not_found
    end
  end

  test "a discarded conversation and an ID that isn't one are not found" do
    @chat.update_column(:discarded_at, Time.current)

    [ @chat.to_param, @chat.id.to_s, "iPhone", "new" ].each do |id|
      get "/conversations/#{id}"
      assert_response :not_found
    end
  end

  test "signed out, it asks for sign-in and then comes back to the link" do
    reset!
    get "/conversations/#{@chat.to_param}"
    assert_redirected_to login_path
    assert_equal "http://www.example.com/conversations/#{@chat.to_param}", session[:return_to_after_authenticating]
  end

end
