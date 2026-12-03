class NoAccountController < ApplicationController

  def show
    if (account = Current.user.default_account)
      redirect_to account_chats_path(account)
      return
    end

    render inertia: "accounts/empty", props: {
      can_create_account: Setting.instance.account_creation_allowed?,
      pending_invitations: PendingInvitations.summary_for(Current.user)
    }
  end

end
