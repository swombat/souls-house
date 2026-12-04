# Site-admin notices about the house's TwitterAPI.io key (YZWlde).
class FieldTweetsMailer < ApplicationMailer

  # TwitterAPI.io refused the house key, and house-paid tweet work is halted
  # (FieldTweets::HouseHaltAlertJob). A 402 is the key's credit; a 401 or 403
  # is the key itself; no status is a key missing from the credentials. The
  # email says which, because the fix differs.
  # Who may receive it is decided again when it is sent: someone who is no
  # longer a site admin gets nothing. It is about the halt the job checked
  # (halted_at): if that one has been lifted, or replaced by a newer halt,
  # nothing is sent for it (Mira, #1257); the newer one has its own alert.
  def house_key_refused(recipient, halted_at)
    setting = Setting.instance
    return unless recipient.site_admin && setting.field_tweets_house_halted_at.present? && setting.field_tweets_house_halted_at == halted_at

    status = setting.field_tweets_house_halt_status
    zone = ActiveSupport::TimeZone[recipient.timezone.to_s] || ActiveSupport::TimeZone["UTC"]
    at = setting.field_tweets_house_halted_at.in_time_zone(zone).strftime("%-d %B %Y, %H:%M %Z")
    cause, step =
      if status == 402
        [ "TwitterAPI.io answered 402: the house key has run out of credit",
          "Add credit to the house's account at https://twitterapi.io, then resume." ]
      elsif status.nil?
        [ "the house's TwitterAPI.io key was missing from its credentials (twitterapi_io.api_key)",
          "Put the key back in the house's credentials and deploy, then resume." ]
      else
        [ "TwitterAPI.io answered #{status}: the house key itself was rejected, not its balance",
          "Check the house's TwitterAPI.io key (credentials, twitterapi_io.api_key) against the one on twitterapi.io, then resume." ]
      end

    mail(to: recipient.email_address, subject: "#{status ? "TwitterAPI.io refused the house key" : "The house has no TwitterAPI.io key"}: tweet cards and the Field are waiting",
      body: "At #{at}, #{cause}.\n\n" \
        "Until someone resumes it, the house asks TwitterAPI.io nothing on its own key: every Field tweet stream the house " \
        "pays for is halted, and tweet cards in conversations wait (they are not given up on). Streams paid by an " \
        "account's own key are not affected.\n\n" \
        "#{step} To resume, tick \"The key is fixed: resume when saved\" on the Tweet streams card in Site Admin → " \
        "Settings, and save:\n" \
        "#{admin_settings_url}\n\n" \
        "Resuming restarts the streams and fetches the cards that waited. This is sent once to each site admin " \
        "for this halt.\n\n#{setting.site_name}",
      content_type: "text/plain")
  end

end
