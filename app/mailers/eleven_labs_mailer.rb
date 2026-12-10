# Site-admin notices about the house's ElevenLabs key (jNyvde).
class ElevenLabsMailer < ApplicationMailer

  # ElevenLabs refused the house key for billing or quota
  # (ElevenLabs::HouseRefusalAlertJob). Sent only for the episode the job
  # checked, and only to someone who is still a site admin.
  def house_key_refused(recipient, refused_at)
    setting = Setting.instance
    return unless recipient.site_admin && setting.eleven_labs_house_refused_at.present? && setting.eleven_labs_house_refused_at == refused_at

    status = setting.eleven_labs_house_refusal_status
    zone = ActiveSupport::TimeZone[recipient.timezone.to_s] || ActiveSupport::TimeZone["UTC"]
    at = refused_at.in_time_zone(zone).strftime("%-d %B %Y, %H:%M %Z")
    cause =
      case status
      when "payment_issue" then "the house's ElevenLabs subscription has a failed or incomplete payment (payment_issue)"
      when "quota_exceeded" then "the house's ElevenLabs account has used up its credits (quota_exceeded)"
      else "ElevenLabs refused the house key for billing (#{status})"
      end

    mail(to: recipient.email_address, subject: "ElevenLabs refused the house key: #{status}",
      body: "At #{at}, #{cause}.\n\n" \
        "Until it is fixed, everything the house pays ElevenLabs for fails: voice-note transcription, Field " \
        "recording transcripts, voice previews, and resident speech for accounts switched onto the house key. " \
        "Accounts using their own ElevenLabs key are not affected. The key itself is fine; the fix is on the " \
        "ElevenLabs account, usually by paying the latest " \
        "invoice or adding credit at https://elevenlabs.io/app/subscription.\n\n" \
        "Nothing needs resuming: the next request that ElevenLabs accepts ends this, and a later refusal sends a " \
        "new alert. This is sent at most once to each site admin for this refusal, and not at all if ElevenLabs " \
        "accepts a request before it goes out.\n\n#{setting.site_name}",
      content_type: "text/plain")
  end

end
