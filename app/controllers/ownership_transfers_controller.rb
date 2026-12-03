class OwnershipTransfersController < ApplicationController

  allow_unauthenticated_access only: %i[show open setup]
  before_action :set_transfer_security_headers

  def show
    token = session[:ownership_transfer_token].to_s.strip.presence
    @transfer = token.present? ? AccountOwnershipTransfer.find_by_token(token) : nil
    session[:return_to_after_authenticating] = ownership_transfer_url unless authenticated?

    render inertia: "ownership_transfers/show", props: show_props(has_token: token.present?)
  end

  # Receive the fragment token via POST body (never in a GET URL or query string)
  # and store it in the encrypted session cookie before redirecting to #show.
  def open
    token = params[:token].to_s.strip.presence
    if token
      session[:ownership_transfer_token] = token
    else
      session.delete(:ownership_transfer_token)
    end

    redirect_to ownership_transfer_path
  end

  # Create or verify the recipient's login from the emailed transfer link
  # without creating an extra personal account or bypassing house signup rules.
  def setup
    token = submitted_transfer_token
    @transfer = token.present? ? AccountOwnershipTransfer.find_by_token(token) : nil
    unless @transfer
      redirect_to ownership_transfer_path, alert: "This ownership transfer link is invalid or has expired."
      return
    end
    unless offer_binding_matches?(@transfer)
      redirect_to ownership_transfer_path,
        alert: "The ownership transfer you were viewing is out of date. Please review the current offer before confirming."
      return
    end

    session[:ownership_transfer_token] = token
    setup_params = params.permit(:password, :password_confirmation, :first_name, :last_name)
    result = @transfer.setup_recipient!(
      token: token,
      current_user: authenticated? ? Current.user : nil,
      password: setup_params[:password],
      password_confirmation: setup_params[:password_confirmation],
      first_name: setup_params[:first_name],
      last_name: setup_params[:last_name],
      offer_id: params[:offer_id].to_s,
      offer_version: params[:offer_version].to_s
    )

    case result[:status]
    when :confirmed
      redirect_to ownership_transfer_path,
        notice: "Email confirmed. Confirm below to accept ownership of #{@transfer.account.name}."
    when :existing_login
      session[:return_to_after_authenticating] = ownership_transfer_url
      redirect_to login_path, notice: "An account for #{@transfer.recipient_email} already exists. Please sign in to continue."
    when :created
      start_new_session_for(result[:user])
      audit(:complete_registration, result[:user])
      redirect_to ownership_transfer_path,
        notice: "Account ready. Confirm below to accept ownership of #{@transfer.account.name}."
    end
  rescue AccountOwnershipTransfer::Error => e
    redirect_to ownership_transfer_path, alert: e.message
  rescue ActiveRecord::RecordInvalid => e
    redirect_to ownership_transfer_path,
      alert: e.record.errors.full_messages.to_sentence
  end

  def accept
    token = submitted_transfer_token
    @transfer = token.present? ? AccountOwnershipTransfer.find_by_token(token) : nil
    unless @transfer
      redirect_to ownership_transfer_path, alert: "This ownership transfer link is invalid or has expired."
      return
    end
    unless offer_binding_matches?(@transfer)
      redirect_to ownership_transfer_path,
        alert: "The ownership transfer you were viewing is out of date. Please review the current offer before confirming."
      return
    end

    @transfer.accept!(
      recipient: Current.user,
      token: token,
      offer_id: params[:offer_id].to_s,
      offer_version: params[:offer_version].to_s
    )
    session.delete(:ownership_transfer_token)
    Current.account = @transfer.account
    audit(:accept_ownership_transfer, @transfer,
          previous_owner_email: @transfer.initiated_by_user.email_address,
          new_owner_email: Current.user.email_address)
    redirect_to account_chats_path(@transfer.account),
      notice: "You are now the owner of #{@transfer.account.name}"
  rescue AccountOwnershipTransfer::Error, ActiveRecord::RecordInvalid => e
    redirect_to ownership_transfer_path, alert: e.message
  end

  private

  def submitted_transfer_token
    params[:token].to_s.strip.presence || session[:ownership_transfer_token].to_s.strip.presence
  end

  def offer_binding_matches?(transfer)
    transfer.present? && transfer.matches_offer_binding?(
      offer_id: params[:offer_id],
      offer_version: params[:offer_version]
    )
  end

  def set_transfer_security_headers
    response.headers["Cache-Control"] = "no-store"
    response.headers["Referrer-Policy"] = "no-referrer"
  end

  def show_props(has_token:)
    unless @transfer
      return {
        offer_id: nil,
        offer_version: nil,
        transfer: nil,
        status: has_token ? "invalid" : "missing"
      }
    end

    signed_in_user = Current.user
    email_matches = signed_in_user.present? && signed_in_user.email_address.to_s.strip.downcase == @transfer.recipient_email
    existing_recipient = User.find_by(email_address: @transfer.recipient_email)

    {
      offer_id: @transfer.to_param,
      offer_version: @transfer.offer_version,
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
