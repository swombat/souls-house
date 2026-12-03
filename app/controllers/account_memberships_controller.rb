class AccountMembershipsController < ApplicationController

  before_action :set_account

  def destroy
    membership = @account.memberships.confirmed.find_by!(user_id: Current.user.id)
    account_name = @account.name
    member_role = membership.role

    if membership.leave!(by: Current.user)
      audit(:leave_account, nil, account_name: account_name, role: member_role)
      Current.user.reload
      next_account = Current.user.default_account
      destination = next_account ? account_chats_path(next_account) : no_account_path
      redirect_to destination, notice: "You have left #{account_name}"
    else
      redirect_to account_users_path(@account), alert: membership.errors.full_messages.to_sentence
    end
  end

  private

  def set_account
    @account = find_current_user_account!(params[:account_id])
  end

end
