class OwnershipTransfersController < ApplicationController

  allow_unauthenticated_access only: :show

  def show
    @transfer = AccountOwnershipTransfer.find_by_token(params[:token])
    session[:return_to_after_authenticating] = request.url unless authenticated?

    render inertia: "ownership_transfers/show", props: show_props
  end

  def accept
    @transfer = AccountOwnershipTransfer.find_by_token(params[:token])
    unless @transfer
      redirect_to ownership_transfer_path(token: params[:token]), alert: "This ownership transfer link is invalid or has expired."
      return
    end

    @transfer.accept!(recipient: Current.user)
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
      can_accept: @transfer.pending? && @transfer.recipient_matches?(signed_in_user)
    }
  end

end
