require "test_helper"
require "webmock/minitest"

module Api
  module V1
    class ServiceConnectionTokensControllerTest < ActionDispatch::IntegrationTest

      setup do
        @agent = agents(:research_assistant)
        @user = users(:user_1)
        @api_key = ApiKey.generate_for(@user, name: "Oura broker", agent: @agent)
        @connection = @agent.account.service_connections.create!(
          connected_by_user: @user,
          provider: "oura",
          external_subject_id: "oura-123",
          management_scope: "personal",
          credential_kind: "oauth2",
          credential_payload_hash: {
            "access_token" => "current-access",
            "refresh_token" => "private-refresh",
            "expires_at" => 2.days.from_now.utc.iso8601
          },
          credential_metadata: { "credential_strategy" => "refresh_broker" }
        )
        @access = @agent.agent_service_accesses.create!(
          service_connection: @connection,
          enabled: true
        )
      end

      test "returns a current token only to an enabled resident" do
        get api_v1_service_connection_access_token_url(@connection.public_id),
          headers: { "Authorization" => "Bearer #{@api_key.raw_token}" }

        assert_response :ok
        json = JSON.parse(response.body)
        assert_equal "current-access", json["access_token"]
        assert_not json.key?("refresh_token")
      end

      test "Google's own key is never handed out, however the connection was granted" do
        @connection.update!(provider: "google_workspace")
        assert_no_difference -> { AuditLog.count } do
          get api_v1_service_connection_access_token_url(@connection.public_id),
            headers: { "Authorization" => "Bearer #{@api_key.raw_token}" }
        end

        assert_response :gone
        assert_match "soulshouse-gws", response.parsed_body["message"]
        assert_not_includes response.body, "current-access"
        assert_not_includes @connection.runtime_credentials(agent: @agent).keys, "access_token_endpoint"
      end

      test "a connection holding Colab gets a key limited to Colab, on record, and keeps its own" do
        grant_colab
        google = stub_google_key(scope: "openid https://www.googleapis.com/auth/userinfo.email #{COLAB}")

        assert_difference -> { AuditLog.where(action: "google_access_token_issued").count }, 1 do
          get_google_key
        end

        assert_response :ok
        assert_equal "colab-only", response.parsed_body["access_token"]
        assert response.parsed_body["expires_at"].present?
        assert_requested google
        assert_equal "current-access", @connection.reload.credential_payload_hash["access_token"]
        assert_includes @connection.runtime_credentials(agent: @agent).keys, "access_token_endpoint"
        record = AuditLog.where(action: "google_access_token_issued").last
        assert_equal [ @connection, @agent.account, @agent.id, "own-script/1" ],
          [ record.auditable, record.account, record.data["agent_id"], record.user_agent ]
        assert_not_includes record.attributes.to_s, "colab-only"
      end

      test "a key Google did not limit to Colab is not handed out" do
        grant_colab
        [ "#{COLAB} https://www.googleapis.com/auth/drive", "openid", nil ].each do |scope|
          stub_google_key(scope:)
          assert_no_difference(-> { AuditLog.count }) { get_google_key }

          assert_response :bad_gateway, scope.inspect
          assert_not_includes response.body, "colab-only", scope.inspect
        end
      end

      # The house holds proxied credentials itself; a resident with access
      # reaches them only through the proxy, never as a token in hand.
      test "a connection the house proxies yields no token, and a person's key gets nothing" do
        %w[read_proxy house_poster connector].each do |strategy|
          @connection.update!(credential_metadata: { "credential_strategy" => strategy })

          get api_v1_service_connection_access_token_url(@connection.public_id),
            headers: { "Authorization" => "Bearer #{@api_key.raw_token}" }

          assert_response :unprocessable_entity, strategy
          assert_not_includes response.body, "current-access", strategy
        end

        @connection.update!(credential_metadata: { "credential_strategy" => "refresh_broker" })
        user_key = ApiKey.generate_for(@user, name: "Person", account: @agent.account)
        get api_v1_service_connection_access_token_url(@connection.public_id),
          headers: { "Authorization" => "Bearer #{user_key.raw_token}" }
        assert_response :forbidden
        assert_not_includes response.body, "current-access"
      end

      test "does not expose a token after resident access is disabled" do
        @access.update!(enabled: false)

        get api_v1_service_connection_access_token_url(@connection.public_id),
          headers: { "Authorization" => "Bearer #{@api_key.raw_token}" }

        assert_response :not_found
      end

      test "does not expose a token while the connection is reauthorizing" do
        @connection.update!(status: "reauthorizing")

        get api_v1_service_connection_access_token_url(@connection.public_id),
          headers: { "Authorization" => "Bearer #{@api_key.raw_token}" }

        assert_response :conflict
        assert_equal "This service connection is not currently connected", JSON.parse(response.body)["error"]
      end

      test "Google rejected refresh returns readable refusal on the first and subsequent calls" do
        grant_colab
        @connection.update!(credential_payload_hash: {
          "access_token" => "expired", "refresh_token" => "private-refresh",
          "expires_at" => 1.minute.ago.iso8601
        })
        credentials = Object.new
        credentials.define_singleton_method(:dig) { |*| "fake-oauth-credential" }
        stub_request(:post, Services::GoogleWorkspaceAdapter::TOKEN_URL)
          .to_return(status: 400, body: { error: "invalid_grant", error_description: "private-provider-body" }.to_json)

        Rails.application.stub(:credentials, credentials) do
          2.times do
            get api_v1_service_connection_access_token_url(@connection.public_id),
              headers: { "Authorization" => "Bearer #{@api_key.raw_token}" }

            assert_response :conflict
            json = response.parsed_body
            assert_equal "provider_reauth_required", json["error"]
            assert_match(/reconnect Google Workspace in Integrations/, json["message"])
            assert_equal @connection.public_id, json["connection_id"]
            assert_nil json["last_good_refresh"]
            assert_not_includes response.body, "private"
          end
        end
        assert_requested :post, Services::GoogleWorkspaceAdapter::TOKEN_URL, times: 1
        assert_equal "reauthorizing", @connection.reload.status
        assert @access.reload.enabled?

        @access.update!(enabled: false)
        get api_v1_service_connection_access_token_url(@connection.public_id),
          headers: { "Authorization" => "Bearer #{@api_key.raw_token}" }
        assert_response :not_found
      end

      test "Google reauthorization reports only a recorded successful refresh" do
        last_good = 2.days.ago.change(usec: 0)
        @connection.update!(provider: "google_workspace", status: "reauthorizing", last_refreshed_at: last_good)
        get api_v1_service_connection_access_token_url(@connection.public_id),
          headers: { "Authorization" => "Bearer #{@api_key.raw_token}" }

        assert_response :conflict
        assert_equal last_good.utc.iso8601, response.parsed_body["last_good_refresh"]
      end

      test "ordinary Google provider errors remain bad gateway without marking reauthorization" do
        grant_colab
        adapter = Services::Definition.fetch("google_workspace").adapter
        adapter.stub(:current_access_token, ->(*) { raise Services::GoogleWorkspaceAdapter::Error, "Google unavailable" }) do
          Services::Definition.fetch("google_workspace").stub(:adapter, adapter) do
            get api_v1_service_connection_access_token_url(@connection.public_id),
              headers: { "Authorization" => "Bearer #{@api_key.raw_token}" }
          end
        end
        assert_response :bad_gateway
        assert_equal "Google unavailable", response.parsed_body["error"]
        assert_equal "connected", @connection.reload.status
      end

      private

      COLAB = Services::GoogleWorkspaceAdapter::COLAB_SCOPE
      private_constant :COLAB

      def grant_colab
        @connection.update!(provider: "google_workspace",
          credential_metadata: { "credential_strategy" => "refresh_broker", "granted_scopes" => [ COLAB, "https://www.googleapis.com/auth/drive" ] })
      end

      def stub_google_key(scope:)
        stub_request(:post, Services::GoogleWorkspaceAdapter::TOKEN_URL)
          .with(body: hash_including("refresh_token" => "private-refresh",
            "scope" => "openid https://www.googleapis.com/auth/userinfo.email #{COLAB}"))
          .to_return(status: 200, body: { access_token: "colab-only", expires_in: 3599, scope: }.compact.to_json)
      end

      def get_google_key
        credentials = Object.new
        credentials.define_singleton_method(:dig) { |*| "fake-oauth-credential" }
        Rails.application.stub(:credentials, credentials) do
          get api_v1_service_connection_access_token_url(@connection.public_id),
            headers: { "Authorization" => "Bearer #{@api_key.raw_token}", "User-Agent" => "own-script/1" }
        end
      end

    end
  end
end
