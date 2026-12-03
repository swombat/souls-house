require "test_helper"

class OwnershipTransfersControllerTest < ActionDispatch::IntegrationTest

  include ActiveJob::TestHelper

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
    post open_ownership_transfer_path, params: { token: raw_token }
    assert_redirected_to ownership_transfer_path
    get ownership_transfer_path
    assert_response :success
    assert_not_includes response.body, raw_token
    assert @personal.reload.owned_by?(@sender)
    assert_not @personal.owned_by?(@recipient)

    # Explicit POST confirms and completes the transfer using the session token.
    post accept_ownership_transfer_path, params: {
      offer_id: transfer.to_param,
      offer_version: transfer.offer_version
    }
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
    team_stream = DeviceStream.create!(account: team, subject_user: @recipient, name: "Member Stream")
    member_key = ApiKey.generate_for(@recipient, name: "Team Member Key", account: team)
    assert memberships(:team_member).leave!(by: @recipient)
    team.add_user!(@recipient, role: "member", skip_confirmation: true)

    get "/api/v1/whiteboards/#{team_board.to_param}", headers: { "Authorization" => "Bearer #{member_key.raw_token}" }
    assert_response :not_found

    # Device-stream recovery stays subject-only after rejoin: shows own stream, never management options.
    get "/api/v1/device_streams/#{team_stream.stream_key}", headers: { "Authorization" => "Bearer #{member_key.raw_token}" }
    assert_response :ok
    assert_equal false, response.parsed_body.dig("device_stream", "manageable")
    assert_nil response.parsed_body.dig("device_stream", "reader_options")

    patch "/api/v1/device_streams/#{team_stream.stream_key}",
          params: { enabled: true },
          headers: { "Authorization" => "Bearer #{member_key.raw_token}" },
          as: :json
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

    post open_ownership_transfer_path, params: { token: raw_token }
    assert_redirected_to ownership_transfer_path
    get ownership_transfer_path
    assert_response :success
    assert_not_includes response.body, raw_token
    assert_nil User.find_by(email_address: new_email)

    assert_no_difference -> { Account.count } do
      post setup_ownership_transfer_path, params: {
        offer_id: transfer.to_param,
        offer_version: transfer.offer_version,
        first_name: "New",
        last_name: "Owner",
        password: "password123",
        password_confirmation: "password123"
      }
    end
    assert_redirected_to ownership_transfer_path

    new_user = User.find_by!(email_address: new_email)
    assert new_user.confirmed?
    assert_equal 0, new_user.accounts.count
    assert_equal "pending", transfer.reload.status

    post accept_ownership_transfer_path, params: {
      offer_id: transfer.to_param,
      offer_version: transfer.offer_version
    }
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
    raw_token = transfer.raw_token

    assert_no_difference -> { User.count } do
      post setup_ownership_transfer_path, params: {
        token: raw_token,
        offer_id: transfer.to_param,
        offer_version: transfer.offer_version,
        password: "password123",
        password_confirmation: "password123"
      }
    end
    assert_redirected_to ownership_transfer_path
    assert_match(/signups are currently closed/i, flash[:alert])
  end

  test "setup rejects cancelled offers without creating a user or session" do
    new_email = "cancelled-setup-recipient@example.com"
    transfer = AccountOwnershipTransfer.issue!(
      account: @personal,
      initiated_by: @sender,
      recipient_email: new_email
    )
    raw_token = transfer.raw_token
    transfer.cancel!(by: @sender)

    assert_no_difference -> { User.count } do
      assert_no_difference -> { Session.count } do
        post setup_ownership_transfer_path, params: {
          token: raw_token,
          offer_id: transfer.to_param,
          offer_version: transfer.offer_version,
          first_name: "Blocked",
          last_name: "User",
          password: "password123",
          password_confirmation: "password123"
        }
      end
    end
    assert_redirected_to ownership_transfer_path
    assert_match(/cancelled/i, flash[:alert])
  end

  test "stale tab cannot accept or set up a different offer or older version after another offer is opened in the same session" do
    account_b = Account.create!(name: "Second Transfer Account", account_type: :team)
    account_b.add_user!(@sender, role: "owner", skip_confirmation: true)

    # 1. Two offers for the same existing recipient: opening B in a second tab
    #    must cause Tab A's accept (and missing binding) to fail closed.
    offer_a = AccountOwnershipTransfer.issue!(
      account: @personal,
      initiated_by: @sender,
      recipient_email: @recipient.email_address
    )
    offer_b = AccountOwnershipTransfer.issue!(
      account: account_b,
      initiated_by: @sender,
      recipient_email: @recipient.email_address
    )

    sign_in @recipient
    post open_ownership_transfer_path, params: { token: offer_a.raw_token }
    assert_redirected_to ownership_transfer_path
    post open_ownership_transfer_path, params: { token: offer_b.raw_token }
    assert_redirected_to ownership_transfer_path

    # Stale Tab A submits offer A's binding while session holds offer B.
    post accept_ownership_transfer_path, params: {
      offer_id: offer_a.to_param,
      offer_version: offer_a.offer_version
    }
    assert_redirected_to ownership_transfer_path
    assert_match(/out of date/i, flash[:alert])
    assert @personal.reload.owned_by?(@sender)
    assert account_b.reload.owned_by?(@sender)
    assert_equal "pending", offer_a.reload.status
    assert_equal "pending", offer_b.reload.status

    # Missing offer binding also fails closed.
    post accept_ownership_transfer_path
    assert_redirected_to ownership_transfer_path
    assert_match(/out of date/i, flash[:alert])
    assert account_b.reload.owned_by?(@sender)

    # Resending offer B rotates offer_version; submitting the old version fails closed.
    stale_b_version = offer_b.offer_version
    offer_b.resend!(by: @sender)
    post open_ownership_transfer_path, params: { token: offer_b.raw_token }
    assert_redirected_to ownership_transfer_path
    post accept_ownership_transfer_path, params: {
      offer_id: offer_b.to_param,
      offer_version: stale_b_version
    }
    assert_redirected_to ownership_transfer_path
    assert_match(/out of date/i, flash[:alert])
    assert account_b.reload.owned_by?(@sender)
  end

  test "stale tab cannot create or verify a recipient login against a different offer in the same session" do
    account_b = Account.create!(name: "Second Setup Account", account_type: :team)
    account_b.add_user!(@sender, role: "owner", skip_confirmation: true)
    new_email = "stale-tab-setup-recipient@example.com"

    offer_a = AccountOwnershipTransfer.issue!(
      account: @personal,
      initiated_by: @sender,
      recipient_email: new_email
    )
    offer_b = AccountOwnershipTransfer.issue!(
      account: account_b,
      initiated_by: @sender,
      recipient_email: new_email
    )

    post open_ownership_transfer_path, params: { token: offer_a.raw_token }
    post open_ownership_transfer_path, params: { token: offer_b.raw_token }

    assert_no_difference -> { User.count } do
      assert_no_difference -> { Session.count } do
        post setup_ownership_transfer_path, params: {
          offer_id: offer_a.to_param,
          offer_version: offer_a.offer_version,
          first_name: "Stale",
          last_name: "Tab",
          password: "password123",
          password_confirmation: "password123"
        }
      end
    end
    assert_redirected_to ownership_transfer_path
    assert_match(/out of date/i, flash[:alert])
    assert_nil User.find_by(email_address: new_email)
    assert @personal.reload.owned_by?(@sender)
    assert account_b.reload.owned_by?(@sender)
  end

  test "raw transfer token stays out of HTTP URLs, request/redirect logs, debug mail delivery logs, mail-job args, and Honeybadger telemetry" do
    dummy_token = "DUMMY_OWNERSHIP_TRANSFER_TOKEN_SENTINEL_987654"
    log_io = StringIO.new
    captured_logger = ActiveSupport::Logger.new(log_io)
    captured_logger.level = Logger::DEBUG

    old_rails_logger = Rails.logger
    old_ac_logger = ActionController::Base.logger
    old_aj_logger = ActiveJob::Base.logger
    old_am_logger = ActionMailer::Base.logger
    controller_events = []
    deliver_events = []
    controller_subscriber = ActiveSupport::Notifications.subscribe("process_action.action_controller") do |*args|
      controller_events << ActiveSupport::Notifications::Event.new(*args).payload
    end
    deliver_subscriber = ActiveSupport::Notifications.subscribe("deliver.action_mailer") do |*args|
      deliver_events << ActiveSupport::Notifications::Event.new(*args).payload
    end

    begin
      Rails.logger = captured_logger
      ActionController::Base.logger = captured_logger
      ActiveJob::Base.logger = captured_logger
      ActionMailer::Base.logger = captured_logger
      ActionMailer::Base.deliveries.clear

      # 1. Enqueue + actual mail delivery under DEBUG logging must never log the token,
      #    and the emailed URL must keep the token strictly in the URL fragment (never in path or query).
      transfer = nil
      assert_enqueued_jobs 1, only: ActionMailer::MailDeliveryJob do
        transfer = AccountOwnershipTransfer.issue!(
          account: @personal,
          initiated_by: @sender,
          recipient_email: "log-check-recipient@example.com"
        )
      end
      real_token = transfer.token_for_url
      job_args_json = enqueued_jobs.last[:args].to_json
      assert_not_includes job_args_json, real_token

      perform_enqueued_jobs only: ActionMailer::MailDeliveryJob
      delivered = ActionMailer::Base.deliveries.last
      assert delivered.present?
      delivered_text = delivered.text_part.body.decoded
      delivered_url = delivered_text[%r{https?://\S+/ownership-transfers\S*}]
      assert delivered_url.present?, "Expected ownership transfer URL in delivered email"
      delivered_uri = URI.parse(delivered_url)
      assert_equal "/ownership-transfers", delivered_uri.path
      assert_nil delivered_uri.query
      assert_match(/\Atoken=.+\z/, delivered_uri.fragment)
      assert_not_includes delivered_uri.request_uri, delivered_uri.fragment.delete_prefix("token=")
      assert_not_includes log_io.string, real_token
      assert_not_includes log_io.string, delivered_uri.fragment.delete_prefix("token=")

      # 2. Verify actual delivery path with a dummy sentinel credential under DEBUG logging.
      transfer.define_singleton_method(:token_for_url) { dummy_token }
      AccountMailer.ownership_transfer(transfer).deliver_now
      dummy_mail = ActionMailer::Base.deliveries.last
      dummy_url = dummy_mail.text_part.body.decoded[%r{https?://\S+/ownership-transfers\S*}]
      dummy_uri = URI.parse(dummy_url)
      assert_equal "/ownership-transfers", dummy_uri.path
      assert_nil dummy_uri.query
      assert_equal "token=#{dummy_token}", dummy_uri.fragment
      assert_not_includes dummy_uri.request_uri, dummy_token
      assert_not_empty deliver_events
      deliver_events.each do |payload|
        assert_equal "[FILTERED]", payload[:mail]
        assert_not_includes payload.to_json, dummy_token
      end
      assert_not_includes log_io.string, dummy_token

      # 3. GET ignores query tokens; POST open/setup/accept keep tokens out of URLs, redirects, and logs.
      get ownership_transfer_path(token: dummy_token)
      assert_response :success
      assert_nil session[:ownership_transfer_token]
      assert_equal "no-referrer", response.headers["Referrer-Policy"]
      assert_equal "no-store", response.headers["Cache-Control"]

      post open_ownership_transfer_path, params: { token: dummy_token }
      assert_redirected_to ownership_transfer_path
      assert_nil URI.parse(response.headers["Location"]).query

      post setup_ownership_transfer_path, params: {
        token: dummy_token,
        first_name: "Dummy",
        last_name: "User",
        password: "password123",
        password_confirmation: "password123"
      }
      assert_redirected_to ownership_transfer_path
      assert_nil URI.parse(response.headers["Location"]).query

      sign_in @recipient
      post accept_ownership_transfer_path, params: { token: dummy_token }
      assert_redirected_to ownership_transfer_path
      assert_nil URI.parse(response.headers["Location"]).query

      assert_not_includes log_io.string, dummy_token
      controller_events.each do |payload|
        assert_not_includes payload[:path].to_s, dummy_token
        assert_not_includes payload[:params].to_json, dummy_token
      end

      # 4. Honeybadger request filtering must scrub the token from notices (params, url, cgi_data).
      hb_config = Honeybadger.config
      assert_includes hb_config[:"request.filter_keys"], "token"
      env = Rack::MockRequest.env_for(
        "https://example.com/ownership-transfers/open",
        method: "POST"
      )
      env["action_dispatch.request.parameters"] = {
        "controller" => "ownership_transfers",
        "action" => "open",
        "token" => dummy_token
      }
      notice = Honeybadger::Notice.new(hb_config, exception: RuntimeError.new("test"), rack_env: env)
      assert_not_includes notice.as_json.to_json, dummy_token
    ensure
      ActiveSupport::Notifications.unsubscribe(controller_subscriber)
      ActiveSupport::Notifications.unsubscribe(deliver_subscriber)
      Rails.logger = old_rails_logger
      ActionController::Base.logger = old_ac_logger
      ActiveJob::Base.logger = old_aj_logger
      ActionMailer::Base.logger = old_am_logger
    end
  end

  test "non-owner cannot initiate ownership transfer" do
    team = accounts(:team_account)
    sign_in @recipient
    post account_ownership_transfer_path(team), params: { recipient_email: users(:regular_user).email_address }
    assert_redirected_to account_path(team)
    assert_nil team.pending_ownership_transfer
  end

end
