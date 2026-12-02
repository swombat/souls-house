require "test_helper"

# A new password ends what the old one let in (jXDBrj): a reset ends every
# session, a change keeps only the browser making it.
class UserPasswordSessionsTest < ActiveSupport::TestCase

  include ActionCable::TestHelper

  setup do
    @user = User.create!(email_address: "pwsess#{SecureRandom.hex(4)}@example.com", password: "password123")
    @client = Doorkeeper::Application.create!(name: "App", uid: "pwsess-#{SecureRandom.hex(4)}",
      redirect_uri: "https://souls.house/cb", scopes: "chat", confidential: false)
    @laptop = @user.sessions.create!
    @desktop = @user.sessions.create!
    @phone = AppSession.create!(user: @user, oauth_application: @client)
    @token = Doorkeeper::AccessToken.create!(app_session: @phone, application: @client, resource_owner_id: @user.id,
      scopes: "chat", expires_in: 3600)
    @grant = Doorkeeper::AccessGrant.create!(application: @client, resource_owner_id: @user.id,
      redirect_uri: "https://souls.house/cb", expires_in: 300, scopes: "chat")

    @other = User.create!(email_address: "pwother#{SecureRandom.hex(4)}@example.com", password: "password123")
    @their_session = @other.sessions.create!
    @their_phone = AppSession.create!(user: @other, oauth_application: @client)
    @their_grant = Doorkeeper::AccessGrant.create!(application: @client, resource_owner_id: @other.id,
      redirect_uri: "https://souls.house/cb", expires_in: 300, scopes: "chat")
  end

  test "a reset ends every web session, app session, token and pending code" do
    @user.end_sessions_after_password_change!

    assert_empty @user.sessions.reload
    assert_equal "user_revoked", @phone.reload.revocation_reason
    assert @token.reload.revoked?
    assert @grant.reload.revoked?
    assert_broadcast_on internal(@user), { type: "disconnect", reconnect: false }
  end

  test "a change keeps only the browser making it, and lets it reconnect" do
    @user.end_sessions_after_password_change!(keep: @laptop)

    assert_equal [ @laptop ], @user.sessions.reload.to_a
    assert @phone.reload.revoked?
    assert @grant.reload.revoked?
    assert_broadcast_on internal(@user), { type: "disconnect", reconnect: true }
  end

  test "another person's sessions are untouched" do
    @user.end_sessions_after_password_change!

    assert Session.exists?(@their_session.id)
    refute @their_phone.reload.revoked?
    refute @their_grant.reload.revoked?
    assert_no_broadcasts internal(@other)
  end

  test "nothing is disconnected if the change rolls back" do
    User.transaction do
      @user.end_sessions_after_password_change!
      raise ActiveRecord::Rollback
    end

    assert_no_broadcasts internal(@user)
    assert_equal 2, @user.sessions.reload.count
  end

  private

  # A browser's cable is identified by the user alone.
  def internal(user)
    "action_cable/#{user.to_gid_param}"
  end

end
