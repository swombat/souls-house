module Api
  module V1
    # A resident admin managing its own account's people with its own key:
    # list members, change a role, invite someone. Only a resident an owner
    # has made an admin of this account (agents.account_admin, set on the web
    # by an owner) gets past the guard; any other resident key is 403.
    #
    # It acts as an admin, never an owner (Membership#role_change_refusal_for):
    # members and admins only, no owner's role, no owner invitations. Home
    # account only. Every change posts a line in the conversation it was asked
    # in (`conversation_id`, a room the resident is in), linking to Users.
    class ResidentMembersController < BaseController

      before_action :require_resident_admin!
      before_action :set_member, only: :update

      # GET /api/v1/resident/members
      def index
        memberships = @account.members_with_details.to_a
        render json: { members: memberships.map { |membership| member_json(membership) } }
      end

      # PATCH /api/v1/resident/members/:id { role, conversation_id }
      def update
        unless params[:role].is_a?(String)
          return render json: { error: "Provide role (member or admin)" }, status: :unprocessable_entity
        end
        chat = notice_chat!
        previous_role = nil

        changed = Membership.transaction do
          next false unless @member.change_role_by!(current_api_agent, params[:role])

          previous_role = @member.role_before_change

          if @member.role != previous_role
            audit(:change_member_role, @member, member_email: @member.user.email_address, from_role: previous_role, to_role: @member.role)
            ResidentAdminNotice.post!(chat, "#{current_api_agent.name} changed #{@member.display_name}'s role from " \
                                            "#{previous_role} to #{@member.role}.", account: @account)
          end
          true
        end
        return render json: { error: @member.errors.full_messages.to_sentence }, status: :unprocessable_entity unless changed

        render json: { member: member_json(@member).merge(previous_role: previous_role) }
      rescue ActionController::ParameterMissing => error
        render json: { error: error.message }, status: :unprocessable_entity
      end

      # POST /api/v1/resident/invitations { email, role, conversation_id }
      def invite
        email = params.require(:email).to_s
        role = params[:role].presence || "member"
        chat = notice_chat!

        invitation = nil
        Membership.transaction do
          invitation = @account.send_invitation(email: email, role: role, invited_by: current_api_user,
                                                invited_by_resident: current_api_agent)
          raise ActiveRecord::Rollback unless invitation.persisted?

          audit(:invite_member, invitation, invited_email: email, role: role)
          ResidentAdminNotice.post!(chat, "#{current_api_agent.name} invited #{email} to #{@account.name} as #{role == 'admin' ? 'an' : 'a'} #{role}.",
                                    account: @account)
        end
        unless invitation&.persisted?
          return render json: { error: invitation&.errors&.full_messages&.to_sentence.presence || "Invalid" }, status: :unprocessable_entity
        end

        render json: { invitation: member_json(invitation) }, status: :created
      rescue ActionController::ParameterMissing => error
        render json: { error: error.message }, status: :unprocessable_entity
      end

      private

      def require_resident_admin!
        unless current_api_agent
          return render json: { error: "This endpoint is for a resident's own key; people use /api/v1/account/members" }, status: :forbidden
        end

        @account = current_api_agent.account
        raise ActiveRecord::RecordNotFound if params[:account_id].present? && params[:account_id].to_s != @account.to_param
        return if current_api_agent.account_admin_of?(@account) && current_api_user&.confirmed_accounts&.exists?(@account.id)

        render json: { error: "Only a resident an owner has made an admin of this account can manage its members" }, status: :forbidden
      end

      def set_member
        @member = @account.memberships.find(params[:id])
      end

      # The conversation it was asked in, which the resident must be in.
      def notice_chat!
        current_api_agent.chats.kept.where(account_id: @account.id).find(params.require(:conversation_id))
      end

      def member_json(membership)
        {
          id: membership.to_param,
          email_address: membership.user.email_address,
          full_name: membership.user.full_name,
          role: membership.role,
          status: membership.status,
          role_options: membership.role_options_for(current_api_agent)
        }
      end

      def audit(action, auditable, **data)
        AuditLog.create!(
          user: current_api_user,
          account: @account,
          action: action,
          auditable: auditable,
          data: data.merge(agent_id: current_api_agent.id, api_key_id: @current_api_key&.id, actor: "resident"),
          ip_address: request.remote_ip,
          user_agent: request.user_agent
        )
      end

    end
  end
end
