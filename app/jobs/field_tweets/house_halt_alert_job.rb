module FieldTweets
  # Tells the house's site admins, by email, that TwitterAPI.io refused the
  # house key and house-paid tweet work has stopped (YZWlde). On 1 Dec 2026
  # the key ran out of credit: the Field stopped collecting and tweet cards
  # stopped loading, and the only trace was a line in Site Admin. Daniel
  # found it two days later through a link that didn't render.
  #
  # Once per halt episode and recipient. Who has been told is kept on the
  # setting (field_tweets_house_halt_alerted_user_ids), recorded only after
  # that recipient's send succeeds, so a failed send isn't the one alert:
  # SweepJob queues this again every few minutes while anyone is still owed.
  # Lifting the halt ends the episode; the next refusal starts a new one.
  #
  # One job sends at a time (a session advisory lock, not waited for): two
  # overlapping jobs would otherwise both read a recipient as untold and
  # both send (Mira, #1257). A job that finds the lock taken does nothing;
  # whatever the holder fails to send, the next sweep queues again.
  class HouseHaltAlertJob < ApplicationJob

    queue_as :default

    LOCK_KEY = "field_tweets_house_halt_alert"

    def self.owed?
      setting = Setting.instance
      return false unless setting.field_tweets_house_halted_at

      (recipients.map(&:id) - Array(setting.field_tweets_house_halt_alerted_user_ids)).any?
    end

    # The same people User#site_admin answers true for: the flag on the
    # user, or a confirmed membership of an enabled site-admin account.
    def self.recipients
      by_account = Membership.confirmed.joins(:account).merge(Account.enabled).where(accounts: { is_site_admin: true }).select(:user_id)
      User.where(is_site_admin: true).or(User.where(id: by_account)).order(:id).to_a
    end

    def perform
      self.class.exclusively { send_owed }
    end

    # => true when the block ran (this caller held the lock). Uncached: a
    # query cache answering the lock or unlock from an earlier call would
    # take nothing, or leave the lock held for the life of the connection.
    def self.exclusively
      connection = ActiveRecord::Base.connection
      key = connection.quote(LOCK_KEY)
      return false unless connection.uncached { connection.select_value("SELECT pg_try_advisory_lock(hashtext(#{key}))") }

      begin
        yield
        true
      ensure
        connection.uncached { connection.select_value("SELECT pg_advisory_unlock(hashtext(#{key}))") }
      end
    end

    private

    def send_owed
      halted_at = Setting.instance.field_tweets_house_halted_at or return

      self.class.recipients.each do |user|
        next if told?(user, halted_at)

        FieldTweetsMailer.house_key_refused(user, halted_at).deliver_now
        record_told(user, halted_at)
      rescue StandardError => error
        Rails.logger.error("[FieldTweets::HouseHaltAlertJob] emailing user #{user.id} failed: #{error.class}")
      end
    end

    def told?(user, halted_at)
      setting = Setting.instance
      setting.field_tweets_house_halted_at != halted_at || Array(setting.field_tweets_house_halt_alerted_user_ids).include?(user.id)
    end

    # Under the setting's lock, and only into the episode it was sent for: a
    # resume (or a new halt) in between leaves the new episode's list alone.
    def record_told(user, halted_at)
      Setting.transaction do
        row = Setting.lock.find(Setting.instance.id)
        next unless row.field_tweets_house_halted_at == halted_at

        row.update!(field_tweets_house_halt_alerted_user_ids: (Array(row.field_tweets_house_halt_alerted_user_ids) | [ user.id ]))
      end
    end

  end
end
