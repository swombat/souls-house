module Api
  module V1
    class AgentsController < BaseController

      skip_before_action :authenticate_api_key!, only: [ :announce ]
      before_action :find_agent_by_uuid, only: [ :announce ]
      before_action :authenticate_with_trigger_token, only: [ :announce ]

      # Residents of one account: the room's (conversation_id), a named account
      # the key may act in (account_id, e.g. a guest account before any room
      # exists there), or else the key's own.
      def index
        account = params[:conversation_id].present? ? actionable_chats.find(params[:conversation_id]).account : requested_account
        agents = account.conversation_agents.active.by_name.to_a
        guest_invites = guest_invites_for(account, agents)
        render json: { agents: agents.map { |a| agent_json(a, account: account, guest_invites: guest_invites) } }
      end

      def activity_preferences
        return head :forbidden unless current_api_agent
        value = params[:share_working_narration]
        return head :unprocessable_entity unless value.in?([ true, false ])
        current_api_agent.update!(share_working_narration: value)
        render json: { share_working_narration: value }
      end

      def show
        account = current_api_account
        agent = account.conversation_agents.find(params[:id])
        guest_invites = guest_invites_for(account, [ agent ])
        render json: { agent: agent_json(agent, account: account, guest_invites: guest_invites) }
      end

      def announce
        unless @agent.hosted?
          return render json: { error: "Resident is deprecated", code: "agent_deprecated" }, status: :conflict
        end

        @agent.update!(
          endpoint_url: params.require(:endpoint_url),
          last_announced_at: Time.current,
          runtime: "external",
          health_state: "healthy",
          consecutive_health_failures: 0
        )

        render json: { status: "ok", endpoint_url: @agent.endpoint_url }
      end

      # Only a resident the key's account can see: the uuid alone used to
      # answer any key in any account.
      def health
        @agent = current_api_account.conversation_agents.find_by!(uuid: params[:uuid])
        render json: {
          runtime: @agent.runtime,
          health_state: @agent.health_state,
          last_check: @agent.last_health_check_at
        }
      end

      private

      def find_agent_by_uuid
        @agent = Agent.find_by!(uuid: params[:uuid])
      end

      def authenticate_with_trigger_token
        token = request.headers["Authorization"]&.delete_prefix("Bearer ")
        expected = @agent.trigger_bearer_token

        return render json: { error: "Invalid or missing trigger token" }, status: :unauthorized if token.blank? || expected.blank?
        render json: { error: "Invalid or missing trigger token" }, status: :unauthorized unless secure_token_match?(token, expected)
      end

      def secure_token_match?(token, expected)
        ActiveSupport::SecurityUtils.secure_compare(token, expected)
      rescue ArgumentError
        false
      end

      def guest_invites_for(account, agents)
        guest_ids = agents.filter_map { |agent| agent.id if agent.account_id != account.id }
        return {} if guest_ids.empty?

        account.guest_memberships.where(agent_id: guest_ids).pluck(:agent_id, :invite_to_new_conversations).to_h
      end

      def agent_json(agent, account:, guest_invites:)
        guest = agent.account_id != account.id
        {
          id: agent.to_param,
          name: agent.name,
          model: agent.model_label,
          colour: agent.colour,
          icon: agent.icon,
          avatar_url: agent.avatar_url,
          active: agent.active?,
          runtime: agent.runtime,
          deprecated: agent.deprecated?,
          unavailability_reason: agent.unavailability_reason,
          guest: guest,
          invite_to_new_conversations: guest ? guest_invites.fetch(agent.id, false) : true
        }
      end

    end
  end
end
