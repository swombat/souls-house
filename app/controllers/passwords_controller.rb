class PasswordsController < ApplicationController

  allow_unauthenticated_access

  # Both forms are reachable without signing in: one sends mail to any
  # address, the other guesses at reset tokens. Counted per IP in
  # RateLimitStore so a test can trip them (the test cache never counts).
  rate_limit to: 5, within: 15.minutes, only: :create, store: RateLimitStore, scope: "password-reset-request",
    with: -> { redirect_to new_password_path, alert: "Too many tries. Try again later." }
  rate_limit to: 10, within: 15.minutes, only: :update, store: RateLimitStore, scope: "password-reset-submit",
    with: -> { redirect_to new_password_path, alert: "Too many tries. Try again later." }

  # After the limits, so a bad token still counts against them.
  before_action :set_user_by_token, only: %i[ edit update ]

  def new
    render inertia: "passwords/new"
  end

  def create
    initiate_password_reset_if_user_exists
    redirect_with_reset_confirmation
  end

  def edit
    render inertia: "passwords/edit", props: { token: params[:token] }
  end

  def update
    reset_password || redirect_with_errors
  end

  private

  def set_user_by_token
    @user = User.find_by_token_for(:password_reset, params[:token])
    redirect_with_invalid_token unless @user&.password_reset_sent_at.present?
  end

  def initiate_password_reset_if_user_exists
    return unless user = find_user_by_email

    audit_as(user, :password_reset_requested, user, requested_at: Time.current)
    user.send_password_reset
  end

  def find_user_by_email
    User.find_by(email_address: params[:email_address])
  end

  def redirect_with_reset_confirmation
    redirect_to login_path, notice: "Password reset instructions sent (if user with that email address exists)."
  end

  def reset_password
    reset = User.transaction do
      @user.update(password_params).tap { |ok| @user.end_sessions_after_password_change! if ok }
    end
    return false unless reset

    audit_as(@user, :password_reset_completed, @user)
    @user.clear_password_reset_token!
    redirect_to login_path, notice: "Password has been reset."
    true
  end

  def redirect_with_errors
    redirect_to edit_password_path(params[:token]), inertia: { errors: @user.errors }
  end

  def redirect_with_invalid_token
    redirect_to new_password_path, alert: "Password reset link is invalid or has expired."
  end

  def password_params
    params.permit(:password, :password_confirmation)
  end

end
