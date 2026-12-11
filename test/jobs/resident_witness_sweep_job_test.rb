require "test_helper"
require "base64"
require "minitest/mock"

class ResidentWitnessSweepJobTest < ActiveJob::TestCase

  setup do
    travel_to Time.utc(2026, 12, 12, 1)
    @previous_flag = ENV["RESIDENT_WITNESS_ENABLED"]
    ENV["RESIDENT_WITNESS_ENABLED"] = "1"
    @batch = ResidentWitnessBatch.create!(day: Date.new(2026, 12, 11))
    @first = entry(@batch, :research_assistant, "a" * 64)
    @second = entry(@batch, :code_reviewer, "b" * 64)
  end

  teardown do
    ENV["RESIDENT_WITNESS_ENABLED"] = @previous_flag
    travel_back
  end

  test "seals a stable batch, upgrades after restart, and serves isolated proofs" do
    today = ResidentWitnessBatch.create!(day: Date.new(2026, 12, 12))
    entry(today, :research_assistant, "c" * 64)
    calendars = []
    ResidentWitnessBridge.stub(:call, ->(**request) do
      assert_equal "advance", request[:operation]
      assert_equal [ @first.digest, @second.digest ], request[:digests]
      assert_nil request[:receipt]
      calendars << request[:calendar]
      { "receipt" => "saved-pending-receipt", "proof_available" => false }
    end) { ResidentWitnessSweepJob.perform_now }
    assert_equal ResidentWitnessBridge::CALENDARS, calendars
    assert @batch.reload.sealed_at?
    assert_not today.reload.sealed_at?
    assert_nil @first.reload.proof

    deleted_leaf = @second.digest
    @second.destroy!
    ResidentWitnessBridge.stub(:call, ->(**request) do
      assert_equal [ @first.digest, deleted_leaf ], request[:digests]
      if request[:operation] == "advance"
        assert_equal "saved-pending-receipt", request[:receipt]
        { "receipt" => "upgraded-receipt", "proof_available" => true }
      else
        assert_equal [ @first.digest ], request[:members]
        { "proofs" => { @first.digest => Base64.strict_encode64("first-proof") } }
      end
    end) { ResidentWitnessSweepJob.perform_now }
    assert_equal "first-proof", @first.reload.proof
    assert_empty @batch.reload.sealed_digests
    assert_empty @batch.calendar_state
  end

  test "the off switch does not even seal a batch" do
    ENV.delete("RESIDENT_WITNESS_ENABLED")
    ResidentWitnessBridge.stub(:call, ->(*) { flunk "disabled calendar call" }) { ResidentWitnessSweepJob.perform_now }
    assert_nil @batch.reload.sealed_at
  end

  private

  def entry(batch, fixture, digest)
    ResidentWitnessEntry.create!(resident_witness_batch_id: batch.id, agent_id: agents(fixture).id, digest: digest)
  end

end
