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
    assert_response :unauthorized
  end

  test "non-owner cannot initiate ownership transfer" do
    team = accounts(:team_account)
    sign_in @recipient
    post account_ownership_transfer_path(team), params: { recipient_email: users(:regular_user).email_address }
    assert_redirected_to account_path(team)
    assert_nil team.pending_ownership_transfer
  end

end
