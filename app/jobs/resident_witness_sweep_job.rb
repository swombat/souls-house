require "base64"

class ResidentWitnessSweepJob < ApplicationJob

  queue_as :default
  limits_concurrency to: 1, key: "resident-witness-sweep", duration: 30.minutes

  RETRY_DAYS = 14
  PROOFS_PER_CALL = 64

  def perform
    return unless ENV["RESIDENT_WITNESS_ENABLED"] == "1"

    today = Time.current.utc.to_date
    cutoff = today - RETRY_DAYS
    ResidentWitnessBatch.where(state: "pending", day: ...cutoff).update_all(
      state: "expired", sealed_digests: [], calendar_state: {}, updated_at: Time.current
    )
    ResidentWitnessBatch.where(state: "pending", day: cutoff...today).order(day: :desc).each do |batch|
      process(batch)
    rescue ResidentWitnessBridge::Unavailable
      Rails.logger.warn("Resident file witness batch temporarily unavailable")
    end
  end

  private

  def process(batch)
    batch.with_lock do
      unless batch.sealed_at?
        digests = entries(batch).order(:digest).pluck(:digest)
        batch.update!(sealed_at: Time.current, sealed_digests: digests)
      end
    end
    if batch.sealed_digests.blank?
      batch.update!(state: "complete")
      return
    end

    receipt = advance(batch)
    return unless receipt

    entries(batch).where(proof: nil).in_batches(of: PROOFS_PER_CALL) do |relation|
      persist_proofs(batch, relation, receipt)
    end
    batch.with_lock do
      # Surviving leaves keep standalone proofs. Don't retain a second copy
      # of the full tree and its individual salted digests after delivery.
      unless entries(batch).where(proof: nil).exists?
        batch.update!(state: "complete", sealed_digests: [], calendar_state: {})
      end
    end
  end

  def advance(batch)
    state = batch.calendar_state
    ResidentWitnessBridge::CALENDARS.each do |calendar|
      previous = state.fetch(calendar, {})
      next if previous["proof_available"] == true

      begin
        result = ResidentWitnessBridge.call(
          operation: "advance", digests: batch.sealed_digests,
          calendar: calendar, receipt: previous["receipt"]
        )
        unless result.is_a?(Hash) && result["receipt"].is_a?(String) &&
            result["receipt"].bytesize.between?(1, 21_848) && [ true, false ].include?(result["proof_available"])
          raise ResidentWitnessBridge::Unavailable, "invalid calendar result"
        end
        # Freeze the member digests before making the first request. A crash
        # before this update can resend the same root, not a different tree.
        state = state.merge(calendar => result.slice("receipt", "proof_available"))
        batch.update!(calendar_state: state)
      rescue ResidentWitnessBridge::Unavailable
        Rails.logger.warn("Resident file witness calendar temporarily unavailable")
      end
    end
    state.values.find { |result| result["proof_available"] == true }&.fetch("receipt")
  end

  def persist_proofs(batch, relation, receipt)
    members = relation.pluck(:digest)
    return if members.empty?

    result = ResidentWitnessBridge.call(
      operation: "proofs", digests: batch.sealed_digests, receipt: receipt, members: members
    )
    proofs = result["proofs"] if result.is_a?(Hash)
    unless proofs.is_a?(Hash) && proofs.keys.sort == members.sort &&
        proofs.values.all? { |proof| proof.is_a?(String) && proof.bytesize.between?(1, 32_768) }
      raise ResidentWitnessBridge::Unavailable, "incomplete proof result"
    end

    # Scope updates to surviving entries; deletion may occur during egress.
    proofs.each do |digest, encoded|
      relation.where(digest: digest).update_all(proof: Base64.strict_decode64(encoded), updated_at: Time.current)
    end
  rescue ArgumentError
    raise ResidentWitnessBridge::Unavailable, "invalid encoded proof", cause: nil
  end

  def entries(batch)
    ResidentWitnessEntry.where(resident_witness_batch_id: batch.id)
  end

end
