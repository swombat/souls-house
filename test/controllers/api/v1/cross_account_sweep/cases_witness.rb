# Resident witness routes hold a digest-only daily collection. The lookup is
# scoped to the calling hosted resident; proof bytes must not cross accounts.
module ApiV1CrossAccountSweep

  def self.witness_key(side)
    return side.resident_key if side.resident.outbound_api_key_id == side.resident_key.id

    key = ApiKey.generate_for(side.user, name: "House runtime", agent: side.resident)
    side.resident.update!(outbound_api_key: key)
    side.resident_key = key
  end

  # Ingress has no target resident: the runtime key is the only identity.
  sweep_self "POST /api/v1/resident_witness/entries", key: :resident,
    refused: { human: :not_found }, own: :created, named: :unprocessable_entity do |side|
    Setting.instance.update!(resident_witness_enabled: true)
    witness_key(side)
    digest = SecureRandom.hex(32)
    entries = ResidentWitnessEntry.where(agent: side.resident)
    {
      path: "/api/v1/resident_witness/entries",
      params: { digest: },
      state: -> { entries.order(:id).pluck(:id, :digest) },
      effect: -> {
        entries.joins(:resident_witness_batch)
          .exists?(digest:, resident_witness_batches: { day: Time.current.utc.to_date })
      }
    }
  end

  sweep "POST /api/v1/resident_witness/proofs/lookup", keys: [ :resident ], refused: { human: :not_found } do |side, _kind|
    Setting.instance.update!(resident_witness_enabled: true)
    witness_key(side)
    digest = Digest::SHA256.hexdigest("cross-account-sweep witness lookup #{side.name}")
    batch = ResidentWitnessBatch.create_or_find_by!(day: Time.current.utc.to_date)
    proof = "synthetic proof for #{side.name}"
    batch.resident_witness_entries.create!(agent: side.resident, digest:, proof:)
    {
      path: "/api/v1/resident_witness/proofs/lookup", params: { digest: },
      seen: Base64.strict_encode64(proof), read: ->(body) { body.fetch("proof") }
    }
  end

end

# The shared sweep harness proves the cross-account denial and no-write
# boundary. This focused assertion also checks that a 404 carries none of the
# owner's private lookup material while the owner can still read its proof.
class Api::V1::CrossAccountSweepWitnessDisclosureTest < ActionDispatch::IntegrationTest

  setup do
    Setting.instance.update!(resident_witness_enabled: true)
  end

  test "a proof lookup is private to its hosted resident key" do
    owner = ApiV1CrossAccountSweep.make_side("witness-owner")
    outsider = ApiV1CrossAccountSweep.make_side("witness-outsider")
    owner_key = ApiV1CrossAccountSweep.witness_key(owner)
    outsider_key = ApiV1CrossAccountSweep.witness_key(outsider)
    digest = Digest::SHA256.hexdigest("synthetic private witness proof")
    proof = "\x00synthetic-proof\xff".b
    batch = ResidentWitnessBatch.create_or_find_by!(day: Time.current.utc.to_date)
    batch.resident_witness_entries.create!(agent: owner.resident, digest:, proof:)
    path = "/api/v1/resident_witness/proofs/lookup"

    post path, params: { digest: }, as: :json, headers: { "Authorization" => "Bearer #{outsider_key.raw_token}" }
    assert_response :not_found
    refute_includes response.body, digest
    refute_includes response.body, Base64.strict_encode64(proof)
    refute_includes response.body, "synthetic-proof"

    post path, params: { digest: }, as: :json, headers: { "Authorization" => "Bearer #{owner_key.raw_token}" }
    assert_response :ok
    assert_equal "proof_available", response.parsed_body["state"]
    assert_equal Base64.strict_encode64(proof), response.parsed_body["proof"]
  end

end
