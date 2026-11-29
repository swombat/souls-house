module Api
  module V1
    module Companion
      # Deliberately NOT BaseController, like EnrollmentsController: the
      # one-use grant and the installation secret are its only authority.
      class PhoneEnrollmentsController < ActionController::API

        def create
          response.headers["Cache-Control"] = "no-store"
          result = PhoneEnrollment.redeem!(params[:enrollment_token], params[:installation_secret], params[:device_request_id])
          return render json: { error: "Invalid enrollment" }, status: :unauthorized unless result

          render json: result, status: :created
        end

      end
    end
  end
end
