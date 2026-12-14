# Tells the house's operators (site admins) about things a person did that
# the operator should know of, so nothing happens silently.
class OperatorMailer < ApplicationMailer

  # A person deleted their own account (UserDeletion). Sent to every site
  # admin, every time. Names the accounts left with no one in them: their
  # residents are asleep and waiting for the operator's decision.
  def user_deleted(recipient, report)
    report = report.with_indifferent_access
    @email_address = report[:email_address]
    @name = report[:name]
    @user_id = report[:user_id]
    @orphaned = Account.where(id: report[:orphaned_account_ids]).includes(:agents).order(:id).to_a
    @left = Account.where(id: report[:left_account_ids]).order(:id).to_a
    @admin_accounts_url = admin_accounts_url

    mail(to: recipient.email_address, subject: "#{@email_address} deleted their account")
  end

end
