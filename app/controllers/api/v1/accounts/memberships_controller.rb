module Api
  module V1
    module Accounts
      class MembershipsController < BaseController

        include ApiAccountAdministration

        before_action :set_administered_account

        def destroy
          membership = @account.memberships.confirmed.find_by!(user_id: current_api_user.id)
          account_name = @account.name
          member_role = membership.role
          return render_invalid(membership) unless membership.leave!(by: current_api_user)

          audit(:leave_account, nil, account_name: account_name, role: member_role)
          render json: { left: { account_id: @account.to_param, account_name: account_name, role: member_role } }
        end

      end
    end
  end
end
