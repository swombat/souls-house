require "test_helper"
require "support/fake_stripe"

class RegistrationsControllerTest < ActionDispatch::IntegrationTest

  test "should get signup page when not authenticated" do
    get signup_path
    assert_response :success
    assert_equal "registrations/new", inertia_component
    assert_equal Billing::Trial.site_offered?, inertia_props["props"]["free_trial_offered"]
  end

  test "signup page only offers the free trial when settings and all checkout catalogue prerequisites hold" do
    with_stripe_env do
      Setting.instance.update!(free_trial_enabled: true)
      get signup_path
      assert_response :success
      assert_equal true, inertia_props["props"]["free_trial_offered"]

      @inertia_props = nil
      Setting.instance.update!(free_trial_enabled: false)
      get signup_path
      assert_response :success
      assert_equal false, inertia_props["props"]["free_trial_offered"]
    end

    Setting.instance.update!(free_trial_enabled: true)

    # Missing Small included offer price: standard Small and Companions are purchasable,
    # but checkout cannot open a trial without the included Small offer.
    with_stripe_env("STRIPE_PRICE_CONVERSATION_INCLUDED" => "") do
      @inertia_props = nil
      get signup_path
      assert_response :success
      assert_equal false, inertia_props["props"]["free_trial_offered"]
    end

    # Missing default account plan (Companions) price: Small offers are purchasable,
    # but checkout cannot open a trial without the default plan.
    with_stripe_env("STRIPE_PRICE_ACCOUNT_COMPANIONS" => "") do
      @inertia_props = nil
      get signup_path
      assert_response :success
      assert_equal false, inertia_props["props"]["free_trial_offered"]
    end
  end

  test "should redirect to root when accessing signup while authenticated" do
    user = users(:user_1)
    post login_path, params: { email_address: user.email_address, password: "password123" }

    get signup_path
    assert_redirected_to root_path
    assert_equal "You are already signed in.", flash[:alert]
  end

  test "should create new user with valid email" do
    assert_difference("User.count", 1) do
      post signup_path, params: {
        email_address: "newuser@example.com"
      }
    end

    assert_redirected_to check_email_path
    assert_equal "Please check your email to confirm your account.", flash[:notice]

    # Verify the user was created without password
    user = User.last
    assert_equal "newuser@example.com", user.email_address
    assert_nil user.password_digest
    assert_not user.confirmed?
  end

  test "should not create user with invalid email" do
    assert_no_difference("User.count") do
      post signup_path, params: {
        email_address: "invalid-email"
      }
    end

    assert_redirected_to signup_path
    follow_redirect!
    errors = inertia_shared_props["errors"]
    assert errors.present?
    assert errors["email_address"].present?
    assert errors["email_address"].any? { |e| e.match?(/invalid/i) }
  end

  test "should not create user with blank email" do
    assert_no_difference("User.count") do
      post signup_path, params: {
        email_address: ""
      }
    end

    assert_redirected_to signup_path
    follow_redirect!
    errors = inertia_shared_props["errors"]
    assert errors.present?
    assert errors["email_address"].present?
  end

  test "should resend confirmation for existing unconfirmed user" do
    # Use unconfirmed user fixture
    user = users(:unconfirmed_user)

    assert_no_difference("User.count") do
      post signup_path, params: {
        email_address: user.email_address
      }
    end

    assert_redirected_to check_email_path
    assert_equal "Confirmation email resent. Please check your inbox.", flash[:notice]
  end

  test "should not allow signup with already confirmed email" do
    user = users(:user_1)

    assert_no_difference("User.count") do
      post signup_path, params: {
        email_address: user.email_address
      }
    end

    assert_redirected_to signup_path
    follow_redirect!
    errors = inertia_shared_props["errors"]
    assert errors.present?
    assert errors["email_address"].present?
    assert errors["email_address"].any? { |e| e.match?(/already registered/i) }
  end

  test "registration returns proper inertia errors structure" do
    post signup_path, params: {
      email_address: "invalid"
    }

    assert_redirected_to signup_path
    follow_redirect!
    errors = inertia_shared_props["errors"]
    assert_kind_of Hash, errors
    assert_kind_of Array, errors["email_address"]
  end

  test "should get check email page" do
    get check_email_path
    assert_response :success
    assert_equal "registrations/check_email", inertia_component
    assert_nil inertia_props["props"]["email"]
  end

  test "signup blocked when disabled" do
    Setting.instance.update!(allow_signups: false)

    get signup_path
    assert_redirected_to root_path
    assert_match(/disabled/, flash[:alert])
  end

  test "should confirm email with valid token" do
    user = User.create!(
      email_address: "toconfirm@example.com"
    )
    membership = user.personal_membership

    get email_confirmation_path(token: membership.confirmation_token_for_url)
    assert_redirected_to set_password_path
    assert_equal "Email confirmed! Please set your password.", flash[:notice]

    user.reload
    assert user.confirmed?
  end

  # A mail scanner opens the link, or the person closes the tab too early (#1583).
  test "the confirmation link keeps working until a password is chosen, then stops" do
    user = User.create!(email_address: "scanned@example.com")
    link = email_confirmation_path(token: user.personal_membership.confirmation_token_for_url)

    open_session { |scanner| scanner.get link }
    confirmed_at = user.personal_membership.reload.confirmed_at
    assert confirmed_at

    get link
    assert_redirected_to set_password_path
    assert_equal confirmed_at, user.personal_membership.reload.confirmed_at
    patch set_password_path, params: { password: "newpassword123", password_confirmation: "newpassword123" }
    assert user.reload.password_digest?

    open_session do |later|
      later.get link
      later.assert_redirected_to signup_path
    end
  end

  test "a second session from the same link cannot replace the password once one is chosen" do
    user = User.create!(email_address: "two-sessions@example.com")
    link = email_confirmation_path(token: user.personal_membership.confirmation_token_for_url)
    other = open_session
    other.get link
    other.assert_redirected_to set_password_path

    get link
    patch set_password_path, params: { password: "ownerpassword1", password_confirmation: "ownerpassword1" }

    sessions = user.sessions.count
    other.patch set_password_path, params: {
      password: "otherpassword1", password_confirmation: "otherpassword1",
      first_name: "Other", last_name: "Person"
    }
    assert user.reload.authenticate("ownerpassword1"), "the second session replaced the password"
    assert_equal sessions, user.sessions.count
    other.assert_redirected_to login_path
    assert_not_equal "Other", user.profile.first_name
    assert_nil other.session[:pending_password_user_id]
  end

  test "the confirmation link still expires after a day without a password" do
    user = User.create!(email_address: "slow@example.com")
    link = email_confirmation_path(token: user.personal_membership.confirmation_token_for_url)
    get link
    travel 25.hours

    get link
    assert_redirected_to signup_path
  end

  test "signing up again after confirming without a password sends a new link that works" do
    user = User.create!(email_address: "halfway@example.com")
    user.personal_membership.confirm!

    post login_path, params: { email_address: user.email_address, password: "anything" }
    assert_redirected_to signup_path
    assert_match(/haven't chosen a password/, flash[:alert])

    assert_emails 1 do
      perform_enqueued_jobs { post signup_path, params: { email_address: user.email_address } }
    end
    assert_redirected_to check_email_path
    mail = ActionMailer::Base.deliveries.last
    assert_equal [ user.email_address ], mail.to
    get mail.text_part.decoded[%r{https?://\S+/email-confirmation\S+}]
    assert_redirected_to set_password_path
  end

  test "an invited person who confirmed without a password gets back to the inviting account" do
    user = User.find_or_invite("invited-halfway@example.com")
    team = accounts(:team)
    invitation = team.memberships.create!(user:, invited_by: users(:admin), role: :member)
    invitation.confirm!

    assert_no_difference -> { Membership.count } do
      post signup_path, params: { email_address: user.email_address }
    end
    assert_redirected_to check_email_path
    get email_confirmation_path(token: invitation.reload.confirmation_token_for_url)
    patch set_password_path, params: { password: "newpassword123", password_confirmation: "newpassword123" }
    assert_redirected_to account_chats_path(team)
  end

  test "should handle invalid confirmation token" do
    get email_confirmation_path(token: "invalid_token")
    assert_redirected_to signup_path
    assert_equal "Invalid or expired confirmation link. Please sign up again.", flash[:alert]
  end

  test "should set password after confirmation" do
    # Create unconfirmed user
    user = User.create!(
      email_address: "newpass@example.com"
    )
    membership = user.personal_membership

    # Simulate email confirmation click
    get email_confirmation_path(token: membership.confirmation_token_for_url)
    assert_redirected_to set_password_path
    follow_redirect!

    assert_response :success
    assert_equal "registrations/set_password", inertia_component

    # Set the password
    patch set_password_path, params: {
      password: "newpassword123",
      password_confirmation: "newpassword123",
      first_name: "New",
      last_name: "User"
    }

    # Their only account is their own and it has no resident yet: the next
    # step is making one, not the marketing home page.
    assert_redirected_to new_account_agent_path(user.reload.personal_account)
    assert_equal "Account setup complete! Welcome!", flash[:notice]

    user.reload
    assert user.authenticate("newpassword123")
  end

  test "a rejected password keeps the names and states the same rule the form shows" do
    user = User.create!(email_address: "shortpass@example.com")
    get email_confirmation_path(token: user.personal_membership.confirmation_token_for_url)
    follow_redirect!
    assert_equal 8, inertia_props["props"]["password_min_length"]
    assert_equal 72, inertia_props["props"]["password_max_length"]
    @inertia_props = nil

    patch set_password_path, params: {
      password: "seven77",
      password_confirmation: "seven77",
      first_name: "Daniel",
      last_name: "Tenner"
    }

    assert_redirected_to set_password_path
    assert_includes flash[:errors], "Password is too short (minimum is 8 characters)"

    follow_redirect!
    page_user = inertia_props["props"]["user"]
    assert_equal "Daniel", page_user["first_name"]
    assert_equal "Tenner", page_user["last_name"]
    assert_nil user.reload.password_digest
  end

  test "an eight character password completes setup" do
    user = User.create!(email_address: "eightpass@example.com")
    get email_confirmation_path(token: user.personal_membership.confirmation_token_for_url)

    patch set_password_path, params: {
      password: "eight888",
      password_confirmation: "eight888",
      first_name: "Eight",
      last_name: "Chars"
    }

    assert_redirected_to new_account_agent_path(user.reload.personal_account)
    assert user.reload.authenticate("eight888")
  end

  test "a blank password does not complete setup" do
    user = User.create!(email_address: "blankpass@example.com")
    get email_confirmation_path(token: user.personal_membership.confirmation_token_for_url)

    patch set_password_path, params: { password: "", password_confirmation: "", first_name: "No", last_name: "Pass" }

    assert_redirected_to set_password_path
    assert_nil user.reload.password_digest
  end

  test "check_email carries normalized signup email in session without exposing it in the URL and supports resend" do
    assert_enqueued_emails 1 do
      post signup_path, params: { email_address: "  ResendMe@Example.com " }
    end

    assert_redirected_to check_email_path
    assert_nil URI.parse(response.location).query
    assert_not_includes response.location, "resendme"

    follow_redirect!
    assert_response :success
    assert_equal "registrations/check_email", inertia_component
    rendered_email = inertia_props["props"]["email"]
    assert_equal "resendme@example.com", rendered_email

    # Visitor triggers resend using the email prop from /check-email
    assert_no_difference("User.count") do
      assert_enqueued_emails 1 do
        post signup_path, params: { email_address: rendered_email }
      end
    end

    assert_redirected_to check_email_path
    assert_nil URI.parse(response.location).query
    assert_equal "Confirmation email resent. Please check your inbox.", flash[:notice]

    @inertia_props = nil
    follow_redirect!
    assert_equal "resendme@example.com", inertia_props["props"]["email"]
  end

  test "confirming email clears pending confirmation email from session" do
    post signup_path, params: { email_address: "clearme@example.com" }
    follow_redirect!
    assert_equal "clearme@example.com", inertia_props["props"]["email"]

    user = User.find_by!(email_address: "clearme@example.com")
    get email_confirmation_path(token: user.personal_membership.confirmation_token_for_url)
    assert_redirected_to set_password_path

    @inertia_props = nil
    get check_email_path
    assert_response :success
    assert_nil inertia_props["props"]["email"]
  end

  test "confirmed email signup attempt clears stale pending confirmation email from session" do
    post signup_path, params: { email_address: "stale-pending@example.com" }
    follow_redirect!
    assert_equal "stale-pending@example.com", inertia_props["props"]["email"]

    post signup_path, params: { email_address: users(:user_1).email_address }
    assert_redirected_to signup_path

    @inertia_props = nil
    get check_email_path
    assert_response :success
    assert_nil inertia_props["props"]["email"]
  end

  private

  def with_stripe_env(overrides = {})
    env = FakeStripe::Helpers::STRIPE_ENV.merge(overrides)
    saved = env.keys.index_with { |key| ENV[key] }
    ENV.update(env)
    yield
  ensure
    saved&.each { |key, value| ENV[key] = value }
  end

end
