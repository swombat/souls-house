class Accounts::OwnershipTransfersController < ApplicationController

  before_action :set_account
  before_action :require_account_owner!

  def create
    transfer = AccountOwnershipTransfer.issue!(
      account: @account,
      initiated_by: Current.user,
      recipient_email: params[:recipient_email]
    )
    audit(:initiate_ownership_transfer, transfer, recipient_email: transfer.recipient_email)
    redirect_to account_users_path(@account),
      notice: "Ownership transfer offer sent to #{transfer.recipient_email}"
  rescue AccountOwnershipTransfer::Error, ActiveRecord::RecordInvalid => e
    redirect_to account_users_path(@account), alert: e.message
  end

  def resend
    transfer = @account.account_ownership_transfers.active.order(created_at: :desc).first
    unless transfer
      redirect_to account_users_path(@account), alert: "No active ownership transfer to resend"
      return
    end

    transfer.resend!(by: Current.user)
    audit(:resend_ownership_transfer, transfer, recipient_email: transfer.recipient_email)
    redirect_to account_users_path(@account),
      notice: "Ownership transfer resent to #{transfer.recipient_email}. Any earlier link is no longer valid."
  rescue AccountOwnershipTransfer::Error, ActiveRecord::RecordInvalid => e
    redirect_to account_users_path(@account), alert: e.message
  end

  def destroy
    transfer = @account.account_ownership_transfers.active.order(created_at: :desc).first
    unless transfer
      redirect_to account_users_path(@account), alert: "No active ownership transfer to cancel"
      return
    end

    transfer.cancel!(by: Current.user)
    audit(:cancel_ownership_transfer, transfer, recipient_email: transfer.recipient_email)
    redirect_to account_users_path(@account), notice: "Ownership transfer cancelled"
  rescue AccountOwnershipTransfer::Error, ActiveRecord::RecordInvalid => e
    redirect_to account_users_path(@account), alert: e.message
  end

  private

  def set_account
    @account = find_current_user_account!(params[:account_id])
  end

end
