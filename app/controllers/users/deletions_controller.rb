# Settings → Delete my account (UserDeletion). The page says what will
# happen to each account first; deleting needs the password and the typed
# confirmation, and is rate-limited like a password change.
class Users::DeletionsController < ApplicationController

  rate_limit to: 10, within: 15.minutes, only: :create, store: RateLimitStore, scope: "account-deletion",
    by: -> { "user:#{Current.user.id}" },
    with: -> {
      flash[:errors] = [ "Too many tries. Try again later." ]
      redirect_to user_deletion_path
    }

  def show
    deletion = UserDeletion.new(Current.user)
    render inertia: "user/deletion", props: {
      confirmation_word: UserDeletion::CONFIRMATION,
      blocking_accounts: deletion.blocking_accounts.map { |account| account_json(account) },
      orphaned_accounts: deletion.orphaned_accounts.map { |account| account_json(account) }
    }
  end

  def create
    user = Current.user
    UserDeletion.new(user).call!(password: params[:password], confirmation: params[:confirmation])
    audit(:delete_own_account, user)
    cookies.delete(authentication_cookie_name)
    Current.session = nil
    redirect_to account_deletion_path, notice: "Your account has been deleted."
  rescue UserDeletion::Refused => error
    flash[:errors] = [ error.message ]
    redirect_to user_deletion_path
  end

  private

  def account_json(account)
    { id: account.to_param, name: account.name, residents: account.agents.order(:name).pluck(:name) }
  end

end
