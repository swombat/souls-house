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
          device = CompanionDevice.authenticate(value)
          return render json: { error: "Invalid device credential" }, status: :unauthorized unless device
          return render json: { error: "Device paused", code: "paused" }, status: :locked if device.paused?

          caps = params[:capabilities].is_a?(Array) ? params[:capabilities] : nil
          if device.phone? && caps
            offered = caps.map(&:to_s).uniq & PhoneEnrollment::CAPABILITIES
            if offered.any? && offered != device.offered_capabilities
              device.with_lock do
                device.reload
                return render json: { error: "Invalid device credential" }, status: :unauthorized if device.revoked_at.present?
                return render json: { error: "Device paused", code: "paused" }, status: :locked if device.paused?

                device.update!(offered_capabilities: offered)
                device.clear_phone_location_share! unless offered.include?("location")
              end
            end
          end

          ticket_value, ticket = CompanionCableTicket.issue!(device)
          render json: {
            device_id: device.to_param,
            cable_ticket: ticket_value,
            expires_at: ticket.expires_at.iso8601(3)
          }, status: :created
        end

      end
    end
  end
end
