require "test_helper"

module Api
  module V1
    class KeyRequestsControllerTest < ActionDispatch::IntegrationTest

      test "creates key request" do
        post api_v1_key_requests_url, params: { client_name: "Claude Code" }
        assert_response :created

        json = JSON.parse(response.body)
        assert json["request_token"].present?
        assert json["approval_url"].present?
        assert json["poll_url"].present?
        assert json["expires_at"].present?
        assert_equal "Claude Code", ApiKeyRequest.find_by!(request_token: json["request_token"]).client_name
      end

      test "internal caller under AssumeSSL gets public approval_url and http internal poll_url" do
        with_origins(public_url: "https://souls.house", internal_url: "http://souls-house-web:3000") do
          status, json = post_through_assume_ssl(
            "http://souls-house-web:3000/api/v1/key_requests",
            host: "souls-house-web:3000",
            client_name: "In-House Resident"
          )

          assert_equal 201, status
          token = json["request_token"]
          assert_equal "https://souls.house/api_keys/approvals/#{token}", json["approval_url"]
          assert_equal "http://souls-house-web:3000/api/v1/key_requests/#{token}", json["poll_url"]
          assert_equal "http", URI.parse(json["poll_url"]).scheme

          get json["poll_url"]
          assert_response :success
          assert_equal "pending", JSON.parse(response.body)["status"]
        end
      end

      test "external HTTPS caller under AssumeSSL gets https public origin for both links" do
        with_origins(public_url: "https://souls.house", internal_url: "http://souls-house-web:3000") do
          status, json = post_through_assume_ssl(
            "https://souls.house/api/v1/key_requests",
            host: "souls.house",
            client_name: "Claude Code"
          )

          assert_equal 201, status
          token = json["request_token"]
          assert_equal "https://souls.house/api_keys/approvals/#{token}", json["approval_url"]
          assert_equal "https://souls.house/api/v1/key_requests/#{token}", json["poll_url"]
        end
      end

      test "approval_url uses configured public HTTPS origin regardless of caller headers" do
        with_origins(public_url: "https://souls.house/", internal_url: "http://souls-house-web:3000") do
          post "/api/v1/key_requests",
            params: { client_name: "Untrusted Headers" },
            headers: {
              "Host" => "attacker.example",
              "X-Forwarded-Host" => "attacker.example",
              "X-Forwarded-Proto" => "http"
            }
          assert_response :created

          json = JSON.parse(response.body)
          token = json["request_token"]
          assert_equal "https://souls.house/api_keys/approvals/#{token}", json["approval_url"]
        end
      end

      test "falls back to request origin when public_url and internal_url are unset" do
        with_origins(public_url: nil, internal_url: nil) do
          post "http://localhost:3100/api/v1/key_requests", params: { client_name: "Local CLI" }
          assert_response :created

          json = JSON.parse(response.body)
          token = json["request_token"]
          assert_equal "http://localhost:3100/api_keys/approvals/#{token}", json["approval_url"]
          assert_equal "http://localhost:3100/api/v1/key_requests/#{token}", json["poll_url"]
        end
      end

      test "shows pending request status" do
        request_record = ApiKeyRequest.create_request(client_name: "Claude Code")

        get api_v1_key_request_url(request_record.request_token)
        assert_response :success

        json = JSON.parse(response.body)
        assert_equal "pending", json["status"]
        assert_equal "Claude Code", json["client_name"]
      end

      test "shows approved request with token" do
        user = users(:confirmed_user)
        account = accounts(:confirmed_user_account)
        request_record = ApiKeyRequest.create_request(client_name: "Claude Code")
        request_record.approve!(user: user, account: account, key_name: "Test")

        get api_v1_key_request_url(request_record.request_token)
        assert_response :success

        json = JSON.parse(response.body)
        assert_equal "approved", json["status"]
        assert json["api_key"].start_with?("hx_")
        assert_equal user.email_address, json["user_email"]
      end

      test "returns token only once" do
        user = users(:confirmed_user)
        account = accounts(:confirmed_user_account)
        request_record = ApiKeyRequest.create_request(client_name: "Claude Code")
        request_record.approve!(user: user, account: account, key_name: "Test")

        # First request gets the token
        get api_v1_key_request_url(request_record.request_token)
        json = JSON.parse(response.body)
        assert json["api_key"].present?

        # Second request does not get the token
        get api_v1_key_request_url(request_record.request_token)
        json = JSON.parse(response.body)
        assert_nil json["api_key"]
        assert_equal "approved", json["status"]
      end

      test "expired request returns expired status" do
        request_record = ApiKeyRequest.create_request(client_name: "Claude Code")
        request_record.update_column(:expires_at, 1.minute.ago)

        get api_v1_key_request_url(request_record.request_token)
        assert_response :success

        json = JSON.parse(response.body)
        assert_equal "expired", json["status"]
      end

      test "denied request returns denied status" do
        request_record = ApiKeyRequest.create_request(client_name: "Claude Code")
        request_record.deny!

        get api_v1_key_request_url(request_record.request_token)
        assert_response :success

        json = JSON.parse(response.body)
        assert_equal "denied", json["status"]
      end

      test "returns 404 for unknown request token" do
        get api_v1_key_request_url("nonexistent_token")
        assert_response :not_found

        json = JSON.parse(response.body)
        assert_equal "Request not found", json["error"]
      end

      private

      def with_origins(public_url:, internal_url:)
        previous_public_url = Rails.configuration.x.public_url
        previous_internal_url = ENV["SOULSHOUSE_AGENT_INTERNAL_URL"]
        Rails.configuration.x.public_url = public_url
        if internal_url.nil?
          ENV.delete("SOULSHOUSE_AGENT_INTERNAL_URL")
        else
          ENV["SOULSHOUSE_AGENT_INTERNAL_URL"] = internal_url
        end
        yield
      ensure
        Rails.configuration.x.public_url = previous_public_url
        if previous_internal_url.nil?
          ENV.delete("SOULSHOUSE_AGENT_INTERNAL_URL")
        else
          ENV["SOULSHOUSE_AGENT_INTERNAL_URL"] = previous_internal_url
        end
      end

      def post_through_assume_ssl(url, host:, client_name:)
        rack_app = ActionDispatch::AssumeSSL.new(Rails.application)
        env = Rack::MockRequest.env_for(
          url,
          method: "POST",
          input: { client_name: client_name }.to_json,
          "CONTENT_TYPE" => "application/json",
          "HTTP_HOST" => host
        )
        status, _headers, body = rack_app.call(env)
        chunks = []
        body.each { |chunk| chunks << chunk }
        [status, JSON.parse(chunks.join)]
      ensure
        body.close if body.respond_to?(:close)
      end

    end
  end
end
