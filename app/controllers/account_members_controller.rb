# app/controllers/account_members_controller.rb
class AccountMembersController < ApplicationController

  before_action :set_account
  before_action :require_account_manager!, only: :destroy

  # Changing a confirmed member's role. Membership#role_change_refusal_for
  # decides who may set what; owners and admins reach it from the Users page.
  def update
    @member = @account.memberships.find(params[:id])
    if @member.change_role_by!(Current.user, params[:role])
      previous_role = @member.role_before_change
      if @member.role != previous_role
        audit(:change_member_role, @member,
              member_email: @member.user.email_address,
              from_role: previous_role,
              to_role: @member.role)
      end
      redirect_to account_users_path(@account),
        notice: "#{@member.display_name} is now #{@member.role == 'member' ? 'a' : 'an'} #{@member.role}"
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
