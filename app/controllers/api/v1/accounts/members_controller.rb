module Api
  module V1
    module Accounts
      # Changing a member's role, and removing a member or withdrawing a
      # pending invitation, as account_members_controller does on the web.
      # Roles: owners set any role, admins move people between member and
      # admin (Membership#role_change_refusal_for). The last owner can't be
      # demoted or removed, and nobody changes or removes themselves.
      class MembersController < BaseController

        include ApiAccountAdministration

        before_action :set_member
        before_action :require_account_manager!, only: :destroy

        # PATCH /api/v1/account/members/:id {role}. The id is the membership's,
        # from GET /api/v1/account.
        def update
          member = @member
          unless params[:role].is_a?(String)
            return render json: { error: "Provide role (#{Membership::ROLES.join(', ')})" }, status: :unprocessable_entity
          end

          unless member.change_role_by!(current_api_user, params[:role])
            status = member.account.role_manageable_by?(current_api_user) ? :unprocessable_entity : :forbidden
            return render json: { error: member.errors.full_messages.to_sentence, errors: member.errors.to_hash }, status: status
          end

          previous_role = member.role_before_change
          if member.role != previous_role
            audit(:change_member_role, member, member_email: member.user.email_address, from_role: previous_role, to_role: member.role)
          end
          render json: {
            member: {
              id: member.to_param,
              email_address: member.user.email_address,
              role: member.role,
              previous_role: previous_role,
              role_options: member.role_options_for(current_api_user)
            }
          }
        end

        def destroy
          member = @member
          member_email = member.user.email_address
          member_role = member.role
          return render_invalid(member) unless member.remove_by!(current_api_user)

          audit(:remove_member, nil, removed_email: member_email, removed_role: member_role)
          render json: { removed: { id: member.to_param, email_address: member_email, role: member_role } }
        end

        private

        def set_member
          @member = Membership.where(account: administrable_accounts).find(params[:id])
          administer!(@member.account)
        end

      end
    end
  end
end
