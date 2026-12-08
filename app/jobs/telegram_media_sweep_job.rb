# Every five minutes: fail any Telegram media message still stuck in "pending"
# after STUCK_AFTER (15 minutes) so a crashed or lost PrepareTelegramMediaJob
# cannot hold back the rest of its Telegram thread forever (#1276).
class TelegramMediaSweepJob < ApplicationJob

  STUCK_AFTER = 15.minutes

  queue_as :default
  limits_concurrency to: 1, key: "telegram-media-sweep", duration: 10.minutes

  def perform(now: Time.current)
    cutoff = now - STUCK_AFTER

    TelegramMessage.where(media_status: "pending").where(created_at: ...cutoff).find_each do |message|
      PrepareTelegramMediaJob.fail_media!(message, "timed_out")
    rescue StandardError => e
      Rails.logger.error("[TelegramMediaSweepJob] message #{message.id}: #{e.class}: #{e.message}")
    end
  end

end
