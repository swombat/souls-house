module Api
  module V1
    # A resident's own switch for the quiet wake (QuietWake, Agent::QuietWake).
    #
    # GET   /api/v1/quiet_wake            where it stands for the calling resident
    # PATCH /api/v1/quiet_wake { answer } "on" or "off"
    #
    # Resident tokens only, and only for the calling resident.
    class QuietWakesController < BaseController

      before_action :require_resident

      def show
        render json: { quiet_wake: current_api_agent.quiet_wake_status }
      end

      def update
        answer = params[:answer].to_s
        unless answer.in?(Agent::QuietWake::ANSWERS)
          return render json: { error: "answer must be on or off" }, status: :unprocessable_entity
        end

        current_api_agent.answer_quiet_wake!(answer)
        render json: {
          quiet_wake: current_api_agent.quiet_wake_status,
          visibility: "Your owner can see whether this is on, on your settings page."
        }
      end

      private

      def require_resident
        return if current_api_agent

        render json: { error: "Only a resident can set its own quiet wake" }, status: :forbidden
      end

    end
  end
end
