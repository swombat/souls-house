class OwnershipTransfersController < ApplicationController

  allow_unauthenticated_access only: %i[show setup]

  def show
    @transfer = AccountOwnershipTransfer.find_by_token(params[:token])
    session[:return_to_after_authenticating] = request.url unless authenticated?

    render inertia: "ownership_transfers/show", props: show_props
  end

  # Create or verify the recipient's login from the emailed transfer link
  # without creating an extra personal account or bypassing house signup rules.
  def setup
    @transfer = AccountOwnershipTransfer.find_by_token(params[:token])
    unless @transfer&.pending?
      redirect_to ownership_transfer_path(token: params[:token]), alert: "This ownership transfer link is invalid or has expired."
      return
    end

    user = User.find_by(email_address: @transfer.recipient_email)

    if user&.password_digest?
      if authenticated? && Current.user.id == user.id && !user.confirmed?
        user.update!(email_confirmed_at: Time.current)
        redirect_to ownership_transfer_path(token: params[:token]),
          notice: "Email confirmed. Confirm below to accept ownership of #{@transfer.account.name}."
      else
        session[:return_to_after_authenticating] = ownership_transfer_url(token: params[:token])
        redirect_to login_path, notice: "An account for #{@transfer.recipient_email} already exists. Please sign in to continue."
      end
      return
    end

    if user.nil? && !Setting.feature_enabled?(:signups)
      redirect_to ownership_transfer_path(token: params[:token]),
        alert: "New signups are currently closed on this house."
      return
    end

    setup_params = params.permit(:password, :password_confirmation, :first_name, :last_name)
    if setup_params[:password].blank?
      redirect_to ownership_transfer_path(token: params[:token]), alert: "Password can't be blank."
      return
    end

    user ||= User.new(email_address: @transfer.recipient_email, skip_initial_personal_account: true)
    user.skip_initial_personal_account = true
    user.password = setup_params[:password]
    user.password_confirmation = setup_params[:password_confirmation]
    user.email_confirmed_at ||= Time.current

    User.transaction do
      user.save!
      profile_data = setup_params.slice(:first_name, :last_name).to_h.compact_blank
      user.profile.update!(profile_data) if profile_data.present?
    end

    start_new_session_for(user)
    audit(:complete_registration, user)
    redirect_to ownership_transfer_path(token: params[:token]),
      notice: "Account ready. Confirm below to accept ownership of #{@transfer.account.name}."
  rescue ActiveRecord::RecordInvalid => e
    redirect_to ownership_transfer_path(token: params[:token]),
      alert: e.record.errors.full_messages.to_sentence
  end

  def accept
    @transfer = AccountOwnershipTransfer.find_by_token(params[:token])
    unless @transfer
      redirect_to ownership_transfer_path(token: params[:token]), alert: "This ownership transfer link is invalid or has expired."
      return
    end

    @transfer.accept!(recipient: Current.user, token: params[:token])
    Current.account = @transfer.account
    audit(:accept_ownership_transfer, @transfer,
          previous_owner_email: @transfer.initiated_by_user.email_address,
          new_owner_email: Current.user.email_address)
    redirect_to account_chats_path(@transfer.account),
      notice: "You are now the owner of #{@transfer.account.name}"
  rescue AccountOwnershipTransfer::Error, ActiveRecord::RecordInvalid => e
    redirect_to ownership_transfer_path(token: params[:token]), alert: e.message
  end

  private

  def show_props
    unless @transfer
      return {
        token: params[:token],
        transfer: nil,
        status: "invalid"
      }
    end

    signed_in_user = Current.user
    email_matches = signed_in_user.present? && signed_in_user.email_address.to_s.strip.downcase == @transfer.recipient_email
    existing_recipient = User.find_by(email_address: @transfer.recipient_email)

    {
      token: params[:token],
      status: @transfer.status,
      transfer: {
        account_name: @transfer.account.name,
        account_type: @transfer.account.account_type,
        recipient_email: @transfer.recipient_email,
        expires_at: @transfer.expires_at.iso8601,
        sender_name: @transfer.initiated_by_user.display_name,
        sender_email: @transfer.initiated_by_user.email_address,
        residents_count: @transfer.account.agents.count,
        account_managed_connections_count: @transfer.account.service_connections.account_managed.where(status: "connected").count,
        personal_name_will_update: @transfer.account.personal? && @transfer.account.default_personal_name_for?(@transfer.initiated_by_user)
      },
      signed_in: signed_in_user.present?,
      signed_in_email: signed_in_user&.email_address,
      signed_in_confirmed: signed_in_user&.confirmed? || false,
      email_matches: email_matches,
      recipient_has_login: existing_recipient&.password_digest? || false,
      allow_signups: Setting.feature_enabled?(:signups),
      password_min_length: User::PASSWORD_LENGTH.min,
      password_max_length: User::PASSWORD_LENGTH.max,
      can_accept: @transfer.pending? && @transfer.recipient_matches?(signed_in_user)
    }
  end

end
