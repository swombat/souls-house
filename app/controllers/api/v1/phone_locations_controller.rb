module Api
  module V1
    # Resident-facing API for reading a phone's latest shared location fix when
    # the owner has granted this resident location access and is actively
    # sharing (eVwpdj). Returns unavailable/stale explicitly rather than passing
    # off an expired or old fix as current.
    class PhoneLocationsController < BaseController

      before_action { response.headers["Cache-Control"] = "no-store" }
      before_action :require_resident
      before_action :find_device

      def show
        result = PhoneLocationShare.read_for_resident!(device: @device, agent: current_api_agent)
        render json: result, status: :ok
      rescue PhoneLocationShare::Refused => error
        render json: { error: error.code }, status: error.status
      end

      private

      def require_resident
        head :forbidden unless current_api_agent
      end

      def find_device
        @device = CompanionDevice.where(account_id: current_api_agent.account_id, kind: "phone").find(params[:companion_device_id])
      end

    end
  end
end
