# Every five minutes: recover follow-up wakes for failed Telegram media whose
# enqueue was rejected, and fail any Telegram media still stuck in "pending"
# after STUCK_AFTER (15 minutes) so a crashed or lost PrepareTelegramMediaJob
# cannot hold back the rest of its Telegram thread forever (#1276).
class TelegramMediaSweepJob < ApplicationJob

  STUCK_AFTER = 15.minutes

  queue_as :default
  limits_concurrency to: 1, key: "telegram-media-sweep", duration: 10.minutes

  def perform(now: Time.current)
    recover_failed_media_wakes
    fail_stuck_pending_media(now - STUCK_AFTER)
  end

  private

  def recover_failed_media_wakes
    TelegramMessage.where(media_status: "failed", wake_enqueued_at: nil).includes(telegram_subscription: :agent).find_each do |message|
      next unless PrepareTelegramMediaJob.undelivered_addressed_message_after?(message)

      PrepareTelegramMediaJob.enqueue_follow_up_wake!(message)
    rescue StandardError => e
      Rails.logger.error("[TelegramMediaSweepJob] wake recovery for message #{message.id}: #{e.class}: #{e.message}")
    end
  end

  def fail_stuck_pending_media(cutoff)
    TelegramMessage.where(media_status: "pending").where(created_at: ...cutoff).find_each do |message|
      PrepareTelegramMediaJob.fail_media!(message, "timed_out")
    rescue StandardError => e
      Rails.logger.error("[TelegramMediaSweepJob] message #{message.id}: #{e.class}: #{e.message}")
    end
  end

end
