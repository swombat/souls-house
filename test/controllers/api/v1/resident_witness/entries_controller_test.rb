require "test_helper"

module Api
  module V1
    module ResidentWitness
      class EntriesControllerTest < ActionDispatch::IntegrationTest

        setup do
          @agent = agents(:research_assistant)
          @agent.update!(runtime: "external")
          @key = ApiKey.generate_for(@agent.account.owner, name: "House runtime", agent: @agent)
          @agent.update!(outbound_api_key: @key)
          @headers = { "Authorization" => "Bearer #{@key.raw_token}" }
          @path = "/api/v1/resident_witness/entries"
          @proof_path = "/api/v1/resident_witness/proofs/lookup"
          @settings = Setting.instance
        end

        test "submits only a digest for the server's UTC collection day and retries idempotently" do
          digest = "a" * 64
          travel_to Time.utc(2026, 12, 11, 0, 5) do
            assert_difference "ResidentWitnessEntry.count", 1 do
              post @path, params: { digest: digest }, headers: @headers, as: :json
            end
            assert_response :created
            assert_equal "2026-12-11", response.parsed_body["day"]
            post @path, params: { digest: digest }, headers: @headers, as: :json
            assert_response :ok
            assert_equal 1, ResidentWitnessEntry.count
            assert_equal Date.new(2026, 12, 11), ResidentWitnessBatch.last.day
          end
        end

        test "rejects malformed or caller-expanded submissions without creating a row" do
          [ "A" * 64, "a" * 63, "a" * 65, 123, nil ].each do |digest|
            post @path, params: { digest: digest }, headers: @headers, as: :json
            assert_response :unprocessable_entity
          end
          post @path, params: { digest: "b" * 64, day: "2020-01-01" }, headers: @headers, as: :json
          assert_response :unprocessable_entity
          post @path, params: { digest: "b" * 64 }, headers: @headers
          assert_response :unsupported_media_type
          assert_empty ResidentWitnessEntry.all
        end

        test "same-day digest collisions and sealed changes return generic conflicts" do
          digest = "c" * 64
          post @path, params: { digest: digest }, headers: @headers, as: :json
          batch = ResidentWitnessBatch.last
          peer = agents(:code_reviewer)
          peer_key = ApiKey.generate_for(peer.account.owner, name: "Peer runtime", agent: peer)
          peer.update!(runtime: "offline", outbound_api_key: peer_key)
          post @path, params: { digest: digest }, headers: { "Authorization" => "Bearer #{peer_key.raw_token}" }, as: :json
          assert_response :conflict
          assert_not_includes response.body, digest
          batch.update!(sealed_at: Time.current, sealed_digests: [ digest ])
          post @path, params: { digest: digest }, headers: @headers, as: :json
          assert_response :ok
          post @path, params: { digest: "d" * 64 }, headers: @headers, as: :json
          assert_response :conflict
          assert_equal digest, batch.resident_witness_entries.find_by!(agent: @agent).digest
          assert_equal [ digest ], batch.reload.sealed_digests
        end

        test "lookup is private, returns proof as strict base64, and marks old proofless entries expired" do
          digest = "e" * 64
          post @path, params: { digest: digest }, headers: @headers, as: :json
          entry = ResidentWitnessEntry.last
          lookup(digest)
          assert_response :ok
          assert_equal "pending", response.parsed_body["state"]
          assert_nil response.parsed_body["proof"]

          peer = agents(:code_reviewer)
          peer_key = ApiKey.generate_for(peer.account.owner, name: "Peer runtime", agent: peer)
          peer.update!(runtime: "offline", outbound_api_key: peer_key)
          lookup(digest, { "Authorization" => "Bearer #{peer_key.raw_token}" })
          assert_response :not_found

          entry.update!(proof: "\x00witness\xff".b)
          lookup(digest)
          assert_response :ok
          assert_equal "proof_available", response.parsed_body["state"]
          assert_equal Base64.strict_encode64(entry.proof), response.parsed_body["proof"]

          batch = entry.resident_witness_batch
          batch.update!(day: 15.days.ago.utc.to_date)
          entry.update!(proof: nil)
          lookup(digest)
          assert_response :ok
          assert_equal "expired", response.parsed_body["state"]
        end

        test "disabled endpoint and non-runtime or non-outbound keys are hidden" do
          @settings.update!(resident_witness_enabled: false)
          lookup("f" * 64)
          assert_response :not_found
          assert_no_difference "ResidentWitnessEntry.count" do
            post @path, params: { digest: "f" * 64 }, headers: @headers, as: :json
            assert_response :not_found
          end
          @settings.update!(resident_witness_enabled: true)

          named_key = ApiKey.generate_for(@agent.account.owner, name: "Named runtime", agent: @agent)
          lookup("f" * 64, { "Authorization" => "Bearer #{named_key.raw_token}" })
          assert_response :not_found

          human_key = ApiKey.generate_for(@agent.account.owner, name: "Human key")
          lookup("f" * 64, { "Authorization" => "Bearer #{human_key.raw_token}" })
          assert_response :not_found
        end

        test "lookup accepts the digest only in filtered JSON and never in a route path" do
          digest = "f" * 64
          post @path, params: { digest: }, headers: @headers, as: :json
          assert_response :created

          lookup(digest)
          assert_response :ok
          assert_equal "[FILTERED]", request.filtered_parameters["digest"]
          assert_equal @proof_path, request.fullpath

          get "#{@path}/#{digest}", headers: @headers
          assert_response :not_found
          post "#{@proof_path}?digest=#{digest}", params: {}, headers: @headers, as: :json
          assert_response :not_found
          post @proof_path, params: { digest:, day: "2020-01-01" }, headers: @headers, as: :json
          assert_response :not_found
          post @proof_path, params: { digest: }, headers: @headers
          assert_response :unsupported_media_type
        end

        private

        def lookup(digest, headers = @headers)
          post @proof_path, params: { digest: }, headers:, as: :json
        end

      end
    end
  end
end
