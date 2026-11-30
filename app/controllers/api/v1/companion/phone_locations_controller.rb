module Api
  module V1
    module Companion
      # Device-facing API for a phone to share a one-off location fix, start or
      # update live location streaming, check whether sharing is still active,
      # and stop/clear sharing. Authenticated strictly by the phone's current
      # device credential.
      class PhoneLocationsController < ActionController::API

        before_action { response.headers["Cache-Control"] = "no-store" }
        before_action :authenticate_phone!

        def show
          share = @device.phone_location_share
          if share&.expired?
            @device.with_lock { PhoneLocationShare.where(companion_device_id: @device.id).delete_all }
            share = nil
          end
          render json: share ? share.status_json : { active: false }, status: :ok
        end

        def create
          share = PhoneLocationShare.record_from_device!(
            device: @device,
            credential_digest: @credential_digest,
            mode: params[:mode].to_s,
            action: params[:share_action],
            duration: params[:duration],
            latitude: params[:latitude],
            longitude: params[:longitude],
            accuracy_meters: params[:accuracy_meters],
            captured_at: params[:captured_at]
          )
          render json: share.status_json, status: :ok
        rescue PhoneLocationShare::Refused => error
          render json: { code: error.code }, status: error.status
        end

        def destroy
          PhoneLocationShare.stop!(device: @device, credential_digest: @credential_digest)
          render json: { active: false }, status: :ok
        rescue PhoneLocationShare::Refused => error
          render json: { code: error.code }, status: error.status
        end

        private

        def authenticate_phone!
          token = request.authorization.to_s.delete_prefix("Bearer ")
          @device = CompanionDevice.authenticate(token)
          return render json: { code: "unauthorized" }, status: :unauthorized unless @device
          return render json: { code: "not_phone" }, status: :forbidden unless @device.phone?

          @credential_digest = CompanionDevice.digest(token)
        end

      end
    end
  end
end
