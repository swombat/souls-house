require "test_helper"
require "base64"
require "minitest/mock"

class ResidentWitnessSweepJobTest < ActiveJob::TestCase

  setup do
    travel_to Time.utc(2026, 12, 12, 1)
    @settings = Setting.instance
    @settings.update!(resident_witness_enabled: true)
    @batch = ResidentWitnessBatch.create!(day: Date.new(2026, 12, 11))
    @first = entry(@batch, :research_assistant, "a" * 64)
    @second = entry(@batch, :code_reviewer, "b" * 64)
  end

  teardown do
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
    @settings.update!(resident_witness_enabled: false)
    ResidentWitnessBridge.stub(:call, ->(*) { flunk "disabled calendar call" }) { ResidentWitnessSweepJob.perform_now }
    assert_nil @batch.reload.sealed_at
  end

  test "a calendar outage is a warning, not a fault" do
    assert_empty faults { sweep(->(**) { raise ResidentWitnessBridge::Unavailable, "calendar unavailable" }) }
    assert_equal "pending", @batch.reload.state
  end

  test "a receipt we reject is reported as ours, and the other calendar still runs" do
    broken, working = ResidentWitnessBridge::CALENDARS
    reported = faults do
      sweep(->(**request) do
        raise ResidentWitnessBridge::Rejected, "witness bridge rejected the exchange" if request[:calendar] == broken

        { "receipt" => "saved", "proof_available" => false }
      end)
    end
    assert_equal [ [ ResidentWitnessSweepJob::BatchRejected, "advance", broken ] ],
      reported.map { |error, options| [ error.class, *options[:context].values_at(:step, :calendar) ] }
    assert_equal [ working ], @batch.reload.calendar_state.keys
    assert_no_match(/#{@first.digest}|#{@second.digest}/, reported.inspect)
  end

  test "a proof that can't be built is reported as ours" do
    reported = faults do
      sweep(->(**request) do
        request[:operation] == "advance" ? { "receipt" => "done", "proof_available" => true } : { "proofs" => {} }
      end)
    end
    assert_equal [ "proofs" ], reported.map { |_, options| options[:context][:step] }
  end

  test "a batch without a proof a day after sealing is reported under one fingerprint, even if every hour looks like an outage" do
    outage = ->(**) { raise ResidentWitnessBridge::Unavailable, "calendar unavailable" }
    sweep(outage)
    travel 23.hours
    assert_empty faults { sweep(outage) }
    travel 1.hour
    reported = faults { 2.times { sweep(outage) } }
    assert_equal [ ResidentWitnessSweepJob::BatchStalled ] * 2, reported.map { |error, _| error.class }
    assert_match(/2026-12-11 still has no proof 24 hours/, reported.first.first.message)
    assert_equal 1, reported.map { |_, options| options[:fingerprint] }.uniq.size
  end

  test "a late proof that arrives in this sweep is not reported as stalled" do
    sweep(->(**) { { "receipt" => "saved", "proof_available" => false } })
    travel 30.hours
    reported = faults do
      sweep(->(**request) do
        next { "receipt" => "done", "proof_available" => true } if request[:operation] == "advance"

        { "proofs" => request[:members].index_with { Base64.strict_encode64("proof") } }
      end)
    end
    assert_empty reported
    assert_equal "complete", @batch.reload.state
  end

  private

  def sweep(bridge)
    ResidentWitnessBridge.stub(:call, bridge) { ResidentWitnessSweepJob.perform_now }
  end

  def faults
    reported = []
    Honeybadger.stub(:notify, ->(error, **options) { reported << [ error, options ] }) { yield }
    reported
  end

  def entry(batch, fixture, digest)
    ResidentWitnessEntry.create!(resident_witness_batch_id: batch.id, agent_id: agents(fixture).id, digest: digest)
  end

end
