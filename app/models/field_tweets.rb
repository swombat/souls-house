# Tweet streams into the Field: the house switch, limits and spend ledger.
# Collection itself is FieldTweets::Sync.
#
# Limits (Setting, admin-editable):
#   field_tweets_daily_import_cap: new tweets imported per account per UTC
#     day (default 50). Over it, returned tweets wait in the backlog.
#   house spend per account per UTC calendar month, by the account's plan
#     (Daniel, YmKGgj 2026-12-20): field_tweets_account_monthly_usd_ceiling
#     for Companions (default $1), field_tweets_partners_monthly_usd_ceiling
#     ($5) and field_tweets_colleagues_monthly_usd_ceiling ($10).
#   field_tweets_site_monthly_usd_ceiling: house spend across all accounts,
#     per Colleagues account (default $20; Daniel, YmKGgj 2026-12-20: "$20 per
#     one of these accounts as the house-wide cap ... that will grow with
#     people upgrading"). The cap is this times the enabled accounts on
#     Colleagues, granted or paid: with none, the house pays for nobody.
#   own key: the source's own_monthly_usd_limit; no house ceiling, the same
#     import cap and retry limits.
#
# Who pays (Daniel, 2026-10-14): the account's own TwitterAPI.io integration
# (a ServiceConnection, Settings → Integrations) when it has one; otherwise
# the house key, but only for accounts a site admin has granted it
# (accounts.field_tweets_house_key, like the shared AI credentials);
# otherwise nobody, and nothing is collected. An account with an integration
# never falls back to the house, even while its key is refused.
#
# Since TwitterAPI.io shut down (2026-12-19, YmKGgj) the house key is X's own
# API (XSearch, the bearer token in the credentials' x block), priced by X.
# An account's own integration is still TwitterAPI.io's.
#
# Every page is reserved before it is asked for, under one lock, at the most
# a page can cost, so two workers can't both take the last of a ceiling.
module FieldTweets

  LOCK_KEY = "field_tweet_ledger"
  # A reservation newer than this is a call still in flight.
  IN_FLIGHT = 10.minutes

  class LimitReached < StandardError; end
  class InactiveSource < StandardError; end

  # Not a setting. Test credentials might carry a key; tests turn this on
  # and use a fake client.
  mattr_accessor :live, default: true
  # Tests set how many Colleagues accounts site_ceiling counts; nil counts them.
  mattr_accessor :colleagues_count_override, default: nil

  module_function

  def setting = Setting.instance

  def enabled? = live && setting.field_tweets_enabled

  def house_key
    Rails.application.credentials.dig(:x, :bearer_token).presence
  end

  # The client, query and prices for who pays.
  def provider_for(funding) = funding == "house" ? XSearch : TwitterApiIo
  def provider_name(funding) = funding == "house" ? "X" : "TwitterAPI.io"

  def house_available?
    enabled? && house_key.present? && setting.field_tweets_house_halted_at.nil? &&
      site_ceiling.positive?
  end

  # House spend across all accounts this month: the setting per enabled
  # Colleagues account (granted or paid). Zero when there are none.
  def site_ceiling(now: Time.current)
    setting.field_tweets_site_monthly_usd_ceiling.to_d * colleagues_count(now: now)
  end

  def colleagues_count(now: Time.current)
    colleagues_count_override || Account.enabled.count { |account| account.plan(now).id == "colleagues" }
  end

  # The house's monthly spend ceiling for this account, by its plan.
  def account_ceiling(account)
    case account.plan.id
    when "colleagues" then setting.field_tweets_colleagues_monthly_usd_ceiling
    when "partners" then setting.field_tweets_partners_monthly_usd_ceiling
    else setting.field_tweets_account_monthly_usd_ceiling
    end.to_d
  end

  def house_available_for?(account) = account.field_tweets_house_key? && house_available?

  NO_FUNDING = "You need to set up a TwitterAPI.io integration first"

  # The account's own TwitterAPI.io connection, if it has a working one.
  def integration_for(account)
    account.service_connections.account_managed.connected.where(provider: "twitterapi_io").order(:id).last
  end

  # "own", "house" or nil (nobody pays, nothing is collected).
  def funding_for(account)
    return "own" if integration_for(account)
    return "house" if account.field_tweets_house_key?

    nil
  end

  def key_for(account, funding)
    case funding
    when "own" then integration_for(account)&.credential_payload_hash&.dig("api_key").presence
    when "house" then house_key
    end
  end

  # A change to who pays (an integration added, removed or given a new key;
  # the house grant turned on or off) is a person's act: a stream stopped
  # for its key, or waiting for someone to pay, tries again now. Paused
  # streams stay paused. Not called for edits that change nothing about
  # paying (ServiceConnection#tweet_funding_changed?).
  def integration_changed!(account)
    source = FieldTweetSource.live.find_by(account_id: account.id) or return
    source.with_lock do
      return if source.removed?

      if source.state == "needs_attention"
        source.resume!
      elsif source.state == "active"
        source.update!(next_attempt_at: Time.current)
      end
    end
  end

  def daily_import_cap = setting.field_tweets_daily_import_cap
  def poll_interval = setting.field_tweets_poll_minutes.minutes

  def month_start(now = Time.current) = now.utc.beginning_of_month
  def day_start(now = Time.current) = now.utc.beginning_of_day

  def imported_today(account, now: Time.current)
    FieldTweet.where(account_id: account.id, created_at: day_start(now)..).count
  end

  def import_allowance_left(account, now: Time.current)
    [ daily_import_cap - imported_today(account, now: now), 0 ].max
  end

  def spent_this_month(scope, now: Time.current)
    scope.since(month_start(now)).sum(:charge_usd).to_d
  end

  # Spacing between the waiting cards fetched again when a halt lifts, so a
  # backlog doesn't arrive at the provider as one burst.
  CARD_REQUEUE_SPACING = 2.seconds

  def house_halted? = Setting.instance.field_tweets_house_halted_at.present?

  # The house key was refused (401, 402 or 403; X since 19 Dec), from a Field
  # stream or a tweet card: every house-paid call stops until a site admin
  # resumes it. On 1–2 Dec 2026 the key ran out of credit and nobody knew
  # for two days (YZWlde), so the first refusal of an episode also tells
  # the site admins (HouseHaltAlertJob). Later refusals while the halt
  # stands change nothing: the episode, its reason and its alert stay the
  # first one's. => true when this call opened the episode.
  #
  # status nil: the house key is missing from the credentials, so nothing
  # was refused; the alert says so in its own words.
  def house_refused!(status, now: Time.current)
    reason = status ? "X refused the house key (#{status})" : "The house's X key is missing from its credentials"
    opened = Setting.transaction(requires_new: true) do
      row = Setting.lock.find(Setting.instance.id)
      next false if row.field_tweets_house_halted_at

      row.update!(field_tweets_house_halted_at: now, field_tweets_house_halt_status: status,
        field_tweets_house_halt_reason: reason,
        field_tweets_house_halt_alerted_user_ids: [])
      true
    end
    ActiveRecord.after_all_transactions_commit { FieldTweets::HouseHaltAlertJob.perform_later } if opened
    opened
  end

  # Fetch the cards that waited for a halt, a couple of seconds apart; cards
  # that failed for other reasons stay as they are. Called when a site admin
  # lifts the halt (Site Admin → Settings) and by every sweep while the
  # house is open, which also catches a card parked in the moment the halt
  # was lifted. Field streams need nothing: each is already scheduled and
  # finds the house open on its next try.
  #
  # Each card queued gets its slot written on it (next_attempt_at), and only
  # cards without a slot, or whose slot passed REQUEUE_GRACE ago without a
  # fetch, are queued: a sweep in the middle of a large batch leaves the
  # batch's spacing alone (Mira, #1257). Calls are serialised by a lock.
  REQUEUE_GRACE = 10.minutes
  REQUEUE_LOCK_KEY = "tweet_embed_requeue_parked"

  #
  # Not gated on the house halt any more: cards go through FxTwitter, which
  # needs no house key, so a Field halt must not hold them (Reed, #1400).
  def requeue_parked_cards!(now: Time.current)
    TweetEmbed.transaction do
      TweetEmbed.connection.execute("SELECT pg_advisory_xact_lock(hashtext(#{TweetEmbed.connection.quote(REQUEUE_LOCK_KEY)}))")
      # New slots start after the last one still outstanding, so cards
      # parked mid-batch join the end of it rather than its middle.
      outstanding = TweetEmbed.parked.where(next_attempt_at: (now - REQUEUE_GRACE)..).maximum(:next_attempt_at)
      start = [ now, outstanding && (outstanding + CARD_REQUEUE_SPACING) ].compact.max
      TweetEmbed.parked.where("next_attempt_at IS NULL OR next_attempt_at < ?", now - REQUEUE_GRACE)
        .order(:parked_at, :id).limit(500).pluck(:id).each_with_index do |id, index|
          slot = start + (index * CARD_REQUEUE_SPACING)
          TweetEmbed.where(id: id).update_all(next_attempt_at: slot, updated_at: now)
          TweetEmbedFetchJob.set(wait_until: slot).perform_later(id)
        end
    end
  end

  # => a reserved FieldTweetCall for one page. Raises LimitReached with the
  # reason a person is shown.
  def reserve!(source, retry_call: false, now: Time.current, claimed_at: nil)
    FieldTweetCall.transaction do
      FieldTweetCall.connection.execute("SELECT pg_advisory_xact_lock(hashtext(#{FieldTweetCall.connection.quote(LOCK_KEY)}))")
      source.reload(lock: true)
      raise InactiveSource if source.removed? || source.state != "active"
      raise InactiveSource if claimed_at && source.sync_claimed_at != claimed_at

      # Read fresh under the lock: a grant revoked or an integration removed
      # since the run began stops the next page, not just the next run.
      account = Account.find(source.account_id)
      funding = funding_for(account)
      raise LimitReached, NO_FUNDING if funding.nil?

      reserve = provider_for(funding).page_reserve

      if funding == "house"
        raise LimitReached, "Tweet collection paid by the house is off" unless house_available_for?(account)

        house = FieldTweetCall.where(funding: "house")
        if spent_this_month(house.where(account_id: source.account_id), now: now) + reserve > account_ceiling(account)
          raise LimitReached, "This account's tweet collection budget for the month is used up"
        end
        if spent_this_month(house, now: now) + reserve > site_ceiling(now: now)
          raise LimitReached, "The house's tweet collection budget for the month is used up"
        end
      else
        raise LimitReached, "Tweet collection is off" unless enabled?

        own = FieldTweetCall.where(funding: "own", account_id: source.account_id)
        if spent_this_month(own, now: now) + reserve > source.own_monthly_usd_limit.to_d
          raise LimitReached, "The limit set for this account's own key is used up for the month"
        end
      end

      FieldTweetCall.create!(account_id: source.account_id, field_tweet_source_id: source.id,
        funding: funding, status: "reserved", charge_usd: reserve, retry: retry_call)
    end
  end

  def status_json(now: Time.current)
    house = FieldTweetCall.where(funding: "house")
    {
      enabled: setting.field_tweets_enabled,
      house_key_configured: house_key.present?,
      house_key_accounts: Account.where(field_tweets_house_key: true).count,
      house_halted_at: setting.field_tweets_house_halted_at&.iso8601,
      house_halt_reason: setting.field_tweets_house_halt_reason,
      cards_waiting: TweetEmbed.parked.count,
      site_monthly_usd_ceiling: setting.field_tweets_site_monthly_usd_ceiling.to_s,
      site_monthly_usd_cap: site_ceiling(now: now).to_s,
      account_monthly_usd_ceiling: setting.field_tweets_account_monthly_usd_ceiling.to_s,
      partners_monthly_usd_ceiling: setting.field_tweets_partners_monthly_usd_ceiling.to_s,
      colleagues_monthly_usd_ceiling: setting.field_tweets_colleagues_monthly_usd_ceiling.to_s,
      daily_import_cap: daily_import_cap,
      poll_minutes: setting.field_tweets_poll_minutes,
      house_spent_this_month: spent_this_month(house, now: now).to_s,
      house_calls_this_month: house.since(month_start(now)).count,
      returned_this_month: house.since(month_start(now)).sum(:returned_count),
      already_stored_this_month: house.since(month_start(now)).sum(:already_stored_count)
    }
  end

end
