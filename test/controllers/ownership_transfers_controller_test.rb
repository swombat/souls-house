require "test_helper"

class OwnershipTransfersControllerTest < ActionDispatch::IntegrationTest

  setup do
    @sender = users(:user_1)
    @recipient = users(:existing_user)
    @personal = accounts(:personal_account)
  end

  test "GET ownership transfer page never transfers ownership; explicit POST transfers and cuts off sender" do
    sign_in @sender
    sender_key = ApiKey.generate_for(@sender, name: "Sender Key", account: @personal)
    chat = @personal.chats.create!(model_id: "openrouter/auto", title: "Private Room")
    whiteboard = @personal.whiteboards.create!(name: "Private Board", content: "Secret", summary: "Board")
    stream = DeviceStream.create!(account: @personal, subject_user: @sender, name: "Phone GPS")

    assert_enqueued_emails 1 do
      post account_ownership_transfer_path(@personal), params: { recipient_email: @recipient.email_address }
    end
    assert_redirected_to account_users_path(@personal)

    transfer = @personal.pending_ownership_transfer
    assert transfer.present?

    # Re-issue cleanly to capture raw token for URL test.
    transfer = AccountOwnershipTransfer.issue!(
      account: @personal,
      initiated_by: @sender,
      recipient_email: @recipient.email_address
    )
    raw_token = transfer.raw_token

    # Signed-in recipient opening GET must NOT mutate ownership.
    sign_in @recipient
    get ownership_transfer_path(token: raw_token)
    assert_response :success
    assert @personal.reload.owned_by?(@sender)
    assert_not @personal.owned_by?(@recipient)

    # Explicit POST confirms and completes the transfer.
    post accept_ownership_transfer_path(token: raw_token)
    assert_redirected_to account_chats_path(@personal)
    assert @personal.reload.owned_by?(@recipient)
    assert_not @personal.accessible_by?(@sender)

    # Sender's stale account URL returns 404 and old human API key is rejected even on messages endpoint.
    sign_in @sender
    get account_users_path(@personal)
    assert_response :not_found

    get "/api/v1/conversations/#{chat.to_param}/messages",
        headers: { "Authorization" => "Bearer #{sender_key.raw_token}" }
    assert_response :not_found

    # Shared API boundary denies account-scoped endpoints like whiteboards (read & edit),
    # while keeping subject-only device-stream recovery open and refusing stream creation.
    get "/api/v1/whiteboards", headers: { "Authorization" => "Bearer #{sender_key.raw_token}" }
    assert_response :not_found

    patch "/api/v1/whiteboards/#{whiteboard.to_param}",
          params: { content: "Tampered", lock_version: whiteboard.lock_version },
          headers: { "Authorization" => "Bearer #{sender_key.raw_token}" },
          as: :json
    assert_response :not_found
    assert_equal "Secret", whiteboard.reload.content

    get "/api/v1/device_streams", headers: { "Authorization" => "Bearer #{sender_key.raw_token}" }
    assert_response :ok
    assert_includes response.parsed_body["device_streams"].map { |s| s["id"] }, stream.stream_key

    post "/api/v1/device_streams",
         params: { name: "New Stream" },
         headers: { "Authorization" => "Bearer #{sender_key.raw_token}" },
         as: :json
    assert_response :not_found

    # Even if the departed user later rejoins a team account, their revoked human key stays denied.
    team = accounts(:team_account)
    team_board = team.whiteboards.create!(name: "Departure Boundary Board", content: "Team Secret", summary: "Board")
    member_key = ApiKey.generate_for(@recipient, name: "Team Member Key", account: team)
    assert memberships(:team_member).leave!(by: @recipient)
    team.add_user!(@recipient, role: "member", skip_confirmation: true)

    get "/api/v1/whiteboards/#{team_board.to_param}", headers: { "Authorization" => "Bearer #{member_key.raw_token}" }
    assert_response :not_found
  end

  test "new recipient without an existing login can set up login from transfer link without creating an extra account" do
    new_email = "brand-new-recipient@example.com"
    transfer = AccountOwnershipTransfer.issue!(
      account: @personal,
      initiated_by: @sender,
      recipient_email: new_email
    )
    raw_token = transfer.raw_token

    get ownership_transfer_path(token: raw_token)
    assert_response :success
    assert_nil User.find_by(email_address: new_email)

    assert_no_difference -> { Account.count } do
      post setup_ownership_transfer_path(token: raw_token), params: {
        first_name: "New",
        last_name: "Owner",
        password: "password123",
        password_confirmation: "password123"
      }
    end
    assert_redirected_to ownership_transfer_path(token: raw_token)

    new_user = User.find_by!(email_address: new_email)
    assert new_user.confirmed?
    assert_equal 0, new_user.accounts.count

    post accept_ownership_transfer_path(token: raw_token)
    assert_redirected_to account_chats_path(@personal)
    assert @personal.reload.owned_by?(new_user)
    assert_not @personal.accessible_by?(@sender)
    assert_equal [ @personal.id ], new_user.reload.confirmed_accounts.pluck(:id)
  end

  test "new recipient onboarding respects disabled house signups" do
    Setting.instance.update!(allow_signups: false)
    new_email = "blocked-signup-recipient@example.com"
    transfer = AccountOwnershipTransfer.issue!(
      account: @personal,
      initiated_by: @sender,
      recipient_email: new_email
    )

    assert_no_difference -> { User.count } do
      post setup_ownership_transfer_path(token: transfer.raw_token), params: {
        password: "password123",
        password_confirmation: "password123"
      }
    end
    assert_redirected_to ownership_transfer_path(token: transfer.raw_token)
    assert_match(/signups are currently closed/i, flash[:alert])
  end

  test "non-owner cannot initiate ownership transfer" do
    team = accounts(:team_account)
    sign_in @recipient
    post account_ownership_transfer_path(team), params: { recipient_email: users(:regular_user).email_address }
    assert_redirected_to account_path(team)
    assert_nil team.pending_ownership_transfer
  end

end
