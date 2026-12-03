# app/mailers/account_mailer.rb
class AccountMailer < ApplicationMailer

  def confirmation(membership)
    @membership = membership
    @user = membership.user
    @account = membership.account
    @confirmation_url = email_confirmation_url(token: membership.confirmation_token_for_url)

    mail(
      to: @user.email_address,
      subject: "Confirm your email address"
    )
  end

  def team_invitation(membership)
    @membership = membership
    @user = membership.user
    @account = membership.account
    @inviter = membership.invited_by
    @confirmation_url = email_confirmation_url(token: membership.confirmation_token_for_url)

    mail(
      to: @user.email_address,
      subject: "You've been invited to join #{@account.name}"
    )
  end

  def ownership_transfer(transfer)
    return unless transfer.pending?

    @transfer = transfer
    @account = transfer.account
    @sender = transfer.initiated_by_user
    @transfer_url = ownership_transfer_url(token: transfer.token_for_url)

    mail(
      to: transfer.recipient_email,
      subject: "#{@sender.display_name} wants to transfer ownership of #{@account.name} to you"
    )
  end

end
