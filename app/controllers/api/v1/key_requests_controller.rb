module Api
  module V1
    class KeyRequestsController < ActionController::API

      rescue_from ActiveRecord::RecordNotFound do
        render json: { error: "Request not found" }, status: :not_found
      end

      def create
        request_record = ApiKeyRequest.create_request(client_name: params[:client_name])

        render json: {
          request_token: request_record.request_token,
          approval_url: build_url(approval_origin, api_key_approval_path(request_record.request_token)),
          poll_url: build_url(poll_origin, api_v1_key_request_path(request_record.request_token)),
          expires_at: request_record.expires_at.iso8601
        }, status: :created
      end

      def show
        request_record = ApiKeyRequest.find_by!(request_token: params[:id])

        response = {
          status: request_record.status_for_client,
          client_name: request_record.client_name
        }

        if request_record.approved?
          raw_token = request_record.retrieve_approved_token!
          if raw_token
            response[:api_key] = raw_token
            response[:user_email] = request_record.api_key.user.email_address
          end
        end

        render json: response
      end

      private

      def approval_origin
        Rails.configuration.x.public_url.presence || poll_origin
      end

      def poll_origin
        internal = parsed_internal_url
        return origin_for_uri(internal) if internal && matches_internal_request?(internal)

        request.base_url
      end

      def parsed_internal_url
        raw = ENV["SOULSHOUSE_AGENT_INTERNAL_URL"].presence
        return unless raw

        uri = URI.parse(raw)
        uri if uri.is_a?(URI::HTTP) && uri.host.present?
      rescue URI::InvalidURIError
        nil
      end

      def matches_internal_request?(uri)
        return false unless request.host.casecmp?(uri.host)
        return true if request.port == uri.port

        uri.port == uri.default_port && !request.raw_host_with_port.match?(/:\d+\z/)
      end

      def origin_for_uri(uri)
        port_part = (uri.port && uri.port != uri.default_port) ? ":#{uri.port}" : ""
        "#{uri.scheme}://#{uri.host}#{port_part}"
      end

      def build_url(origin, path)
        "#{origin.to_s.chomp("/")}#{path}"
      end

    end
  end
end
