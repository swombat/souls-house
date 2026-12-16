require "test_helper"
require "support/app_oauth_test_helper"

module Api
  module V1
    # The cross-account boundary of /api/v1/invitations, which the sweep can't
    # hold (an API key's pending list is empty for every caller, #1335). One
    # person with a pending invitation into a second account: their OAuth
    # sign-in lists and accepts it; their home-account key, delegated for
    # that one account only, neither lists it nor can accept it.
    class InvitationsControllerTest < ActionDispatch::IntegrationTest

      include AppOauthTestHelper

      setup do
        @user = users(:existing_user)
        @home = accounts(:existing_user_account)
        @user.update!(default_account_id: @home.id)
        inviter = User.create!(email_address: "inviter-#{SecureRandom.hex(4)}@invitations.test", password: "inviter-password-123")
        @elsewhere = Account.create!(name: "Elsewhere", account_type: :team, granted_plan: "partners")
        Membership.create!(account: @elsewhere, user: inviter, role: :owner, confirmed_at: 1.day.ago)
        @invitation = Membership.create!(account: @elsewhere, user: @user, role: :member, invited_by: inviter)
        assert_not @invitation.confirmed?
        @home_key = ApiKey.generate_for(@user, name: "Home key", account: @home)
        @client = create_app_client
        @tokens = sign_in_device
      end

      test "an OAuth sign-in lists the pending invitation into the second account; the home-account key does not" do
        get api_v1_invitations_path, headers: bearer(@tokens)
        assert_response :success
        assert_equal [ @invitation.to_param ], response.parsed_body["invitations"].map { |i| i["id"] }

        [ {}, { account_id: @elsewhere.to_param } ].each do |params|
          get api_v1_invitations_path(params), headers: key_header
          assert_response :success
          assert_equal [], response.parsed_body["invitations"], "home-account key, #{params.inspect}"
        end
      end

      test "the home-account key cannot accept the second account's invitation; OAuth can" do
        post accept_api_v1_invitation_path(@invitation), headers: key_header
        assert_response :not_found
        assert_not @invitation.reload.confirmed?

        post accept_api_v1_invitation_path(@invitation), headers: bearer(@tokens)
        assert_response :success
        assert @invitation.reload.confirmed?
        assert response.parsed_body.dig("invitation", "accepted")
      end

      private

      def key_header = { "Authorization" => "Bearer #{@home_key.raw_token}" }

    end
  end
end
