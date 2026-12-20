require "test_helper"

# A resident an owner has made an admin of its own account (agents.account_admin)
# manages that account's people and integrations with its own key, as an admin
# and never as an owner; each change leaves a line in the room it was asked in.
module Api
  module V1
    class ResidentMembersTest < ActionDispatch::IntegrationTest

      setup do
        @team = accounts(:team)
        @owner = users(:owner)
        @admin_resident = @team.agents.create!(name: "Lume", system_prompt: "Test", runtime: "external", account_admin: true)
        @plain_resident = @team.agents.create!(name: "Mira", system_prompt: "Test", runtime: "external")
        @chat = @team.chats.new(model_id: "openrouter/auto", title: "People", manual_responses: true)
        @chat.agents = [ @admin_resident, @plain_resident ]
        @chat.save!
        @admin_headers = auth(ApiKey.generate_for(@owner, name: "Lume", agent: @admin_resident))
        @plain_headers = auth(ApiKey.generate_for(@owner, name: "Mira", agent: @plain_resident))
        @person_headers = auth(ApiKey.generate_for(@owner, name: "Owner", account: @team))
      end

      def auth(key) = { "Authorization" => "Bearer #{key.raw_token}" }

      test "a resident admin changes a role, with an audit row and a line in the room" do
        member = memberships(:team_member_user)

        get api_v1_resident_members_path, headers: @admin_headers
        assert_response :success
        listed = response.parsed_body["members"].find { |m| m["id"] == member.to_param }
        assert_equal %w[admin member], listed["role_options"]

        assert_difference -> { @chat.messages.count }, 1 do
          patch api_v1_resident_member_path(member), params: { role: "admin", conversation_id: @chat.to_param },
                                                     headers: @admin_headers, as: :json
        end

        assert_response :success
        assert_equal "admin", member.reload.role
        assert_equal "Lume changed #{member.display_name}'s role from member to admin.", @chat.messages.order(:id).last.content
        log = AuditLog.where(action: "change_member_role").order(:id).last
        assert_equal @admin_resident.id, log.data["agent_id"]
        assert_equal "resident", log.data["actor"]
      end

      test "a resident admin is never an owner" do
        patch api_v1_resident_member_path(memberships(:team_member_user)), params: { role: "owner", conversation_id: @chat.to_param },
                                                                       headers: @admin_headers, as: :json
        assert_response :unprocessable_entity
        assert_equal "Only an owner can make someone an owner", response.parsed_body["error"]

        patch api_v1_resident_member_path(memberships(:team_owner)), params: { role: "member", conversation_id: @chat.to_param },
                                                                 headers: @admin_headers, as: :json
        assert_response :unprocessable_entity
        assert_equal "owner", memberships(:team_owner).reload.role

        post api_v1_resident_invitations_path, params: { email: "boss@example.com", role: "owner", conversation_id: @chat.to_param },
                                               headers: @admin_headers, as: :json
        assert_response :unprocessable_entity
        assert_not @team.memberships.joins(:user).exists?(users: { email_address: "boss@example.com" })
        assert_equal 0, @chat.messages.count
      end

      test "a resident admin invites a member or an admin, and the room hears of it" do
        post api_v1_resident_invitations_path, params: { email: "dad@example.com", role: "admin", conversation_id: @chat.to_param },
                                               headers: @admin_headers, as: :json

        assert_response :created
        invitation = @team.memberships.joins(:user).find_by!(users: { email_address: "dad@example.com" })
        assert_equal "admin", invitation.role
        assert_equal @owner, invitation.invited_by
        assert_match(/Lume invited dad@example.com/, @chat.messages.order(:id).last.content)
      end

      test "a plain resident, a resident admin elsewhere and a missing room are refused" do
        patch api_v1_resident_member_path(memberships(:team_member_user)), params: { role: "admin", conversation_id: @chat.to_param },
                                                                       headers: @plain_headers, as: :json
        assert_response :forbidden
        get api_v1_resident_members_path, headers: @plain_headers
        assert_response :forbidden

        other = @team.chats.new(model_id: "openrouter/auto", title: "Not hers", manual_responses: true)
        other.agents = [ @plain_resident ]
        other.save!
        patch api_v1_resident_member_path(memberships(:team_member_user)), params: { role: "admin", conversation_id: other.to_param },
                                                                       headers: @admin_headers, as: :json
        assert_response :not_found
        assert_equal "member", memberships(:team_member_user).reload.role

        get api_v1_resident_members_path, headers: @person_headers
        assert_response :forbidden
      end

      test "no key can set the admin switch over the API" do
        Setting.instance.update!(allow_agents: true)
        patch api_v1_resident_path(@plain_resident), params: { agent: { account_admin: true, name: "Mira K" } }, headers: @person_headers, as: :json
        assert_response :success
        assert_equal "Mira K", @plain_resident.reload.name, "the rest of the update went through"
        assert_not @plain_resident.account_admin?
      end

      test "a resident admin manages account-managed connections, not a person's own" do
        managed = @team.service_connections.create!(
          connected_by_user: @owner, provider: "honeybadger", external_subject_id: "ra-managed", external_identity: "org",
          management_scope: "account_managed", credential_kind: "token", credential_fingerprint: "ra-managed",
          credential_payload_hash: { "token" => "test-only" }, credential_metadata: { "credential_strategy" => "static" }
        )
        personal = @team.service_connections.create!(
          connected_by_user: @owner, provider: "honeybadger", external_subject_id: "ra-personal", external_identity: "me",
          management_scope: "personal", credential_kind: "token", credential_fingerprint: "ra-personal",
          credential_payload_hash: { "token" => "test-only" }, credential_metadata: { "credential_strategy" => "static" }
        )

        patch api_v1_resident_service_connection_path(managed.public_id), params: { label: "Org" }, headers: @admin_headers, as: :json
        assert_response :success
        assert_equal "Org", managed.reload.label

        patch api_v1_resident_service_connection_path(managed.public_id), params: { label: "Nope" }, headers: @plain_headers, as: :json
        assert_response :not_found

        patch api_v1_resident_service_connection_path(personal.public_id), params: { label: "Nope" }, headers: @admin_headers, as: :json
        assert_response :not_found
      end

      test "a resident admin gives and removes a resident's access to an account-managed connection, even on a plain member's key" do
        managed = @team.service_connections.create!(
          connected_by_user: @owner, provider: "honeybadger", external_subject_id: "ra-access", external_identity: "org",
          management_scope: "account_managed", credential_kind: "token", credential_fingerprint: "ra-access",
          credential_payload_hash: { "token" => "test-only" }, credential_metadata: { "credential_strategy" => "static" }
        )
        member = memberships(:team_member_user).user
        assert_not @team.service_credentials_manageable_by?(member)
        member_key_headers = auth(ApiKey.generate_for(member, name: "Lume via a member", agent: @admin_resident))

        [ @admin_headers, member_key_headers ].each do |headers|
          patch resident_access_api_v1_resident_service_connection_path(managed.public_id, resident_id: @plain_resident.to_param),
                params: { enabled: true, conversation_id: @chat.to_param }, headers: headers, as: :json
          assert_response :success
          assert AgentServiceAccess.find_by(agent: @plain_resident, service_connection: managed).enabled?

          patch resident_access_api_v1_resident_service_connection_path(managed.public_id, resident_id: @plain_resident.to_param),
                params: { enabled: false, conversation_id: @chat.to_param }, headers: headers, as: :json
          assert_response :success
          assert_not AgentServiceAccess.find_by(agent: @plain_resident, service_connection: managed).enabled?
        end

        patch resident_access_api_v1_resident_service_connection_path(managed.public_id, resident_id: @admin_resident.to_param),
              params: { enabled: true, conversation_id: @chat.to_param }, headers: @plain_headers, as: :json
        assert_response :not_found

        delete api_v1_resident_service_connection_path(managed.public_id), params: { conversation_id: @chat.to_param },
                                                                           headers: member_key_headers, as: :json
        assert_response :success
      end

    end
  end
end
