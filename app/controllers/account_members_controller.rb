# app/controllers/account_members_controller.rb
class AccountMembersController < ApplicationController

  before_action :set_account
  before_action :require_account_manager!, only: :destroy
  before_action :require_account_owner!, only: :update

  def update
    @member = @account.memberships.find(params[:id])
    old_role = @member.role

    if @member.change_role!(params[:role], by: Current.user)
      audit(:change_member_role, @member,
            member_email: @member.user.email_address,
            from_role: old_role,
            to_role: @member.role)
      redirect_to account_users_path(@account),
        notice: "#{@member.display_name} is now #{@member.role}"
    else
      redirect_to account_users_path(@account),
        alert: @member.errors.full_messages.to_sentence
    end
  end

  def destroy
    @member = @account.memberships.find(params[:id])
    member_email = @member.user.email_address
    member_role = @member.role

    if @member.remove_by!(Current.user)
      audit(:remove_member, nil,
            removed_email: member_email,
            removed_role: member_role)
      redirect_to account_users_path(@account),
        notice: "Member removed successfully"
    else
      redirect_to account_users_path(@account),
        alert: @member.errors.full_messages.to_sentence
    end
  end

  private

  def set_account
    @account = find_current_user_account!(params[:account_id])
  end

end
