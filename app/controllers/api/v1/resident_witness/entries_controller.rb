module Api
  module V1
    module ResidentWitness
      class EntriesController < BaseController

        wrap_parameters false
        prepend_before_action :require_resident_witness_enabled!
        before_action :require_hosted_runtime!

        def create
          return head :unsupported_media_type unless request.media_type == "application/json"

          body = request.request_parameters
          unless body.is_a?(Hash) && body.keys == [ "digest" ] &&
              body["digest"].is_a?(String) && body["digest"].match?(/\A[0-9a-f]{64}\z/)
            return render json: { error: "digest must be a lowercase 64-character hexadecimal string" },
              status: :unprocessable_entity
          end

          day = Time.current.utc.to_date
          batch = ResidentWitnessBatch.create_or_find_by!(day: day)
          result = nil

          batch.with_lock do
            existing = batch.resident_witness_entries.find_by(agent: current_api_agent)
            if existing
              result = existing.digest == body["digest"] ? :idempotent : :conflict
            elsif batch.sealed?
              result = :conflict
            elsif batch.resident_witness_entries.count >= 4096
              result = :conflict
            elsif batch.resident_witness_entries.exists?(digest: body["digest"])
              result = :conflict
            else
              batch.resident_witness_entries.create!(agent: current_api_agent, digest: body["digest"])
              result = :created
            end
          end

          case result
          when :created
            render json: { day: day.iso8601, state: "pending" }, status: :created
          when :idempotent
            render json: { day: day.iso8601, state: "pending" }, status: :ok
          else
            render json: { error: "Witness entry conflicts with the day's collection" }, status: :conflict
          end
        end

        def lookup
          # A digest in a URL can survive in proxy logs even when Rails filters it.
          return head :unsupported_media_type unless request.media_type == "application/json"

          body = request.request_parameters
          digest = body["digest"] if body.is_a?(Hash) && body.keys == [ "digest" ]
          raise ActiveRecord::RecordNotFound unless digest.is_a?(String) && digest.match?(/\A[0-9a-f]{64}\z/)

          entry = ResidentWitnessEntry.joins(:resident_witness_batch)
            .where(agent_id: current_api_agent.id, digest: digest)
            .order("resident_witness_batches.day DESC")
            .first
          raise ActiveRecord::RecordNotFound unless entry

          render json: {
            day: entry.resident_witness_batch.day.iso8601,
            state: witness_state(entry),
            proof: entry.proof.present? ? Base64.strict_encode64(entry.proof) : nil
          }
        end

        private

        def require_resident_witness_enabled!
          head :not_found unless Setting.resident_witness_enabled?
        end

        def require_hosted_runtime!
          agent = current_api_agent
          return if agent&.hosted? && @current_api_key&.id == agent.outbound_api_key_id &&
            !@current_api_key.resident_named?

          head :not_found
        end

        def witness_state(entry)
          return "proof_available" if entry.proof.present?
          return "expired" if entry.resident_witness_batch.day < Time.current.utc.to_date - ResidentWitnessSweepJob::RETRY_DAYS

          "pending"
        end

      end
    end
  end
end
