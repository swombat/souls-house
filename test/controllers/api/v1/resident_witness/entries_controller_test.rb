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
          @previous_enabled = ENV["RESIDENT_WITNESS_ENABLED"]
          ENV["RESIDENT_WITNESS_ENABLED"] = "1"
        end

        teardown do
          if @previous_enabled.nil?
            ENV.delete("RESIDENT_WITNESS_ENABLED")
          else
            ENV["RESIDENT_WITNESS_ENABLED"] = @previous_enabled
          end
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
          get "#{@path}/#{digest}", headers: @headers
          assert_response :ok
          assert_equal "pending", response.parsed_body["state"]
          assert_nil response.parsed_body["proof"]

          peer = agents(:code_reviewer)
          peer_key = ApiKey.generate_for(peer.account.owner, name: "Peer runtime", agent: peer)
          peer.update!(runtime: "offline", outbound_api_key: peer_key)
          get "#{@path}/#{digest}", headers: { "Authorization" => "Bearer #{peer_key.raw_token}" }
          assert_response :not_found

          entry.update!(proof: "\x00witness\xff".b)
          get "#{@path}/#{digest}", headers: @headers
          assert_response :ok
          assert_equal "proof_available", response.parsed_body["state"]
          assert_equal Base64.strict_encode64(entry.proof), response.parsed_body["proof"]

          batch = entry.resident_witness_batch
          batch.update!(day: 15.days.ago.utc.to_date)
          entry.update!(proof: nil)
          get "#{@path}/#{digest}", headers: @headers
          assert_response :ok
          assert_equal "expired", response.parsed_body["state"]
        end

        test "disabled endpoint and non-runtime or non-outbound keys are hidden" do
          ENV.delete("RESIDENT_WITNESS_ENABLED")
          get "#{@path}/#{'f' * 64}", headers: @headers
          assert_response :not_found
          ENV["RESIDENT_WITNESS_ENABLED"] = "1"

          named_key = ApiKey.generate_for(@agent.account.owner, name: "Named runtime", agent: @agent)
          get "#{@path}/#{'f' * 64}", headers: { "Authorization" => "Bearer #{named_key.raw_token}" }
          assert_response :not_found

          human_key = ApiKey.generate_for(@agent.account.owner, name: "Human key")
          get "#{@path}/#{'f' * 64}", headers: { "Authorization" => "Bearer #{human_key.raw_token}" }
          assert_response :not_found
        end

      end
    end
  end
end
