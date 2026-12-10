module ElevenLabs
  # Tells the site admins, by email, that ElevenLabs refused the house key
  # for billing or quota (ElevenLabsHouseKey). Once per episode and recipient;
  # a recipient is recorded only after their send succeeds, and the recurring
  # schedule (config/recurring.yml) runs this again while anyone is owed.
  # One job sends at a time, as FieldTweets::HouseHaltAlertJob (#1257).
  class HouseRefusalAlertJob < ApplicationJob

    queue_as :default

    LOCK_KEY = "eleven_labs_house_refusal_alert"

    def self.owed?
      setting = Setting.instance
      return false unless setting.eleven_labs_house_refused_at

      (recipients.map(&:id) - Array(setting.eleven_labs_house_refusal_alerted_user_ids)).any?
    end

    # The same people as the TwitterAPI.io alert: User#site_admin.
    def self.recipients = FieldTweets::HouseHaltAlertJob.recipients

    def perform
      return unless self.class.owed?

      exclusively { send_owed }
    end

    private

    def exclusively
      connection = ActiveRecord::Base.connection
      key = connection.quote(LOCK_KEY)
      return unless connection.uncached { connection.select_value("SELECT pg_try_advisory_lock(hashtext(#{key}))") }

      begin
        yield
      ensure
        connection.uncached { connection.select_value("SELECT pg_advisory_unlock(hashtext(#{key}))") }
      end
    end

    def send_owed
      refused_at = Setting.instance.eleven_labs_house_refused_at or return

      self.class.recipients.each do |user|
        next if told?(user, refused_at)

        ElevenLabsMailer.house_key_refused(user, refused_at).deliver_now
        record_told(user, refused_at)
      rescue StandardError => error
        Rails.logger.error("[ElevenLabs::HouseRefusalAlertJob] emailing user #{user.id} failed: #{error.class}")
      end
    end

    def told?(user, refused_at)
      setting = Setting.instance
      setting.eleven_labs_house_refused_at != refused_at || Array(setting.eleven_labs_house_refusal_alerted_user_ids).include?(user.id)
    end

    def record_told(user, refused_at)
      Setting.transaction do
        row = Setting.lock.find(Setting.instance.id)
        next unless row.eleven_labs_house_refused_at == refused_at

        row.update!(eleven_labs_house_refusal_alerted_user_ids: (Array(row.eleven_labs_house_refusal_alerted_user_ids) | [ user.id ]))
      end
    end

  end
end
