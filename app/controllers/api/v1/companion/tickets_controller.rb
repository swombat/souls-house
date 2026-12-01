module Api
  module V1
    module Companion
      # Issues a fresh one-use ActionCable ticket for a device that already holds
      # the current credential (for example, a phone returning to the foreground
      # within the 60-second credential-rotation recovery window). Never accepts
      # previous credentials or weakens rotation recovery invariants.
      class TicketsController < ActionController::API

        def create
          response.headers["Cache-Control"] = "no-store"
          bearer = request.headers["Authorization"]
          value = bearer.delete_prefix("Bearer ") if bearer.is_a?(String) && bearer.start_with?("Bearer ")
          caps = params[:capabilities].is_a?(Array) ? params[:capabilities] : nil
          result = CompanionDevice.issue_ticket!(value, capabilities: caps)
          render json: result, status: :created
        rescue CompanionDevice::Paused
          render json: { error: "Device paused", code: "paused" }, status: :locked
        rescue CompanionDevice::InvalidCredential
          render json: { error: "Invalid device credential" }, status: :unauthorized
        end

      end
    end
  end
end
