# An owner making one of the account's residents an admin of it, or a member
# again, from the Users page. It is the same flag (agents.account_admin) and
# the same rule as the switch on the resident's own settings page
# (AgentSettingsParams): owners only, web only, never on a personal account,
# and a resident's role is only ever member or admin.
class Accounts::ResidentRolesController < ApplicationController

  ROLES = %w[member admin].freeze

  before_action :set_account

  def update
    unless @account.owned_by?(Current.user) && !@account.personal?
      return redirect_to account_users_path(@account), alert: "Only an owner can change a resident's role"
    end

    role = params[:role].to_s
    unless ROLES.include?(role)
      return redirect_to account_users_path(@account), alert: "A resident can be a member or an admin"
    end

    agent = @account.agents.active.find(params[:id])
    previous_role = nil
    agent.with_lock do
      previous_role = agent.account_admin? ? "admin" : "member"
      agent.update!(account_admin: role == "admin")
    end

    if role != previous_role
      audit(:change_resident_role, agent, resident_name: agent.name, from_role: previous_role, to_role: role)
    end
    redirect_to account_users_path(@account), notice: "#{agent.name} is now #{role == 'admin' ? 'an admin' : 'a member'}"
  end

  private

  def set_account
    @account = find_current_user_account!(params[:account_id])
  end

end
