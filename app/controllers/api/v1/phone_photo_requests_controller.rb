module Api
  module V1
    # Resident-facing API for requesting a foreground photo from a phone
    # granted to this resident in a specific conversation (eVwpdj).
    class PhonePhotoRequestsController < BaseController

      before_action :require_resident
      before_action :find_device

      def create
        chat = find_chat
        return render json: { error: "conversation_not_found" }, status: :not_found unless chat

        timeout = params[:timeout_seconds].present? ? Integer(params[:timeout_seconds]) : PhonePhotoRequest::DEFAULT_TIMEOUT
        request_row = PhonePhotoRequest.start!(device: @device, agent: current_api_agent, chat: chat,
          reason: params[:reason], timeout_seconds: timeout)
        render json: presented(request_row), status: :accepted
      rescue ArgumentError
        render json: { error: "invalid_timeout" }, status: :unprocessable_entity
      rescue PhonePhotoRequest::Refused => error
        render json: { error: error.code }, status: error.status
      end

      def show
        request_row = PhonePhotoRequest.where(companion_device: @device, agent: current_api_agent).find(params[:id])
        request_row.expire_if_past!
        render json: presented(request_row)
      end

      private

      def require_resident
        head :forbidden unless current_api_agent
      end

      def find_device
        @device = CompanionDevice.where(account_id: current_api_agent.account_id, kind: "phone").find(params[:companion_device_id])
      end

      def find_chat
        chat_id = Chat.decode_id(params[:chat_id].to_s)
        Chat.where(account_id: current_api_agent.account_id).find_by(id: chat_id)
      rescue Hashids::InputError
        nil
      end

      def presented(req)
        {
          id: req.obfuscated_id,
          state: req.state,
          chat_id: req.chat.to_param,
          shown_at: req.shown_at&.iso8601(3),
          deadline: req.deadline.iso8601(3),
          completed_at: req.completed_at&.iso8601(3),
          message_id: req.message&.to_param
        }
      end

    end
  end
end
