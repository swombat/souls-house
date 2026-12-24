require "base64"

class ResidentWitnessSweepJob < ApplicationJob

  queue_as :default
  limits_concurrency to: 1, key: "resident-witness-sweep", duration: 30.minutes

  RETRY_DAYS = 14
  PROOFS_PER_CALL = 64
  # Calendars normally reach a Bitcoin block within hours of the submission.
  STALLED_AFTER = 24.hours

  # Raised to nobody: these name the fault for Honeybadger.
  class BatchRejected < StandardError; end
  class BatchStalled < StandardError; end

  def perform
    return unless Setting.resident_witness_enabled?

    today = Time.current.utc.to_date
    cutoff = today - RETRY_DAYS
    ResidentWitnessBatch.where(state: "pending", day: ...cutoff).update_all(
      state: "expired", sealed_digests: [], calendar_state: {}, updated_at: Time.current
    )
    ResidentWitnessBatch.where(state: "pending", day: cutoff...today).order(day: :desc).each do |batch|
      advance_or_report(batch)
    end
  end

  private

  def advance_or_report(batch)
    begin
      process(batch)
    rescue ResidentWitnessBridge::Unavailable
      Rails.logger.warn("Resident file witness batch temporarily unavailable")
    rescue ResidentWitnessBridge::Rejected => error
      report_rejected(batch, error, step: "proofs")
    end

    # Whatever the cause, including one that looks like an outage every hour.
    return unless batch.state == "pending" && batch.sealed_at? && batch.sealed_at <= STALLED_AFTER.ago

    report(BatchStalled, batch, "still has no proof #{((Time.current - batch.sealed_at) / 1.hour).floor} hours after it was sealed")
  end

  def report_rejected(batch, error, **context)
    report(BatchRejected, batch, "failed on our side, not the calendar's: #{error.message}", **context)
  end

  # One Honeybadger fault per batch and kind: the hourly repeats join it
  # rather than opening more. No digests, receipts or resident ids.
  def report(kind, batch, problem, **context)
    message = "Resident file witness batch for #{batch.day} #{problem}"
    Rails.logger.error([ message, context.presence&.to_json ].compact.join(" "))
    Honeybadger.notify(
      kind.new(message), context: { batch_id: batch.id, day: batch.day.iso8601, **context },
      fingerprint: "#{kind.name}-#{batch.id}"
    )
  end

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
          raise ResidentWitnessBridge::Rejected, "invalid calendar result"
        end
        # Freeze the member digests before making the first request. A crash
        # before this update can resend the same root, not a different tree.
        state = state.merge(calendar => result.slice("receipt", "proof_available"))
        batch.update!(calendar_state: state)
      rescue ResidentWitnessBridge::Unavailable
        Rails.logger.warn("Resident file witness calendar temporarily unavailable")
      rescue ResidentWitnessBridge::Rejected => error
        report_rejected(batch, error, step: "advance", calendar: calendar)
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
      raise ResidentWitnessBridge::Rejected, "incomplete proof result"
    end

    # Scope updates to surviving entries; deletion may occur during egress.
    proofs.each do |digest, encoded|
      relation.where(digest: digest).update_all(proof: Base64.strict_decode64(encoded), updated_at: Time.current)
    end
  rescue ArgumentError
    raise ResidentWitnessBridge::Rejected, "invalid encoded proof", cause: nil
  end

  def entries(batch)
    ResidentWitnessEntry.where(resident_witness_batch_id: batch.id)
  end

end
