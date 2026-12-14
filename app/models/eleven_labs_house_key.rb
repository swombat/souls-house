# The house's own ElevenLabs key (credentials ai.eleven_labs.api_token), as
# opposed to an account's. On 10 Dec 2026 an unpaid overage invoice made
# ElevenLabs refuse it (401 payment_issue), and the first anyone heard was a
# voice note failing for Daniel (eqZLRj). So a billing or quota refusal of
# the house key opens an episode and tells the site admins once
# (ElevenLabs::HouseRefusalAlertJob), the way a refused TwitterAPI.io key
# does since #1257. Unlike that halt, nothing is paused: requests carry on,
# and the first one that succeeds ends the episode. The next refusal after
# that is a new episode with its own alert.
module ElevenLabsHouseKey

  module_function

  # status: ElevenLabs's detail.status (ElevenLabsRefusal::BILLING). Later
  # refusals while the episode is open change nothing. => true when this call
  # opened it. Never raises: the caller is already raising the refusal.
  def refused!(status, now: Time.current)
    opened = Setting.transaction(requires_new: true) do
      row = Setting.lock.find(Setting.instance.id)
      next false if row.eleven_labs_house_refused_at

      row.update!(eleven_labs_house_refused_at: now, eleven_labs_house_refusal_status: status.to_s.first(64),
        eleven_labs_house_refusal_alerted_user_ids: [])
      true
    end
    ActiveRecord.after_all_transactions_commit { ElevenLabs::HouseRefusalAlertJob.perform_later } if opened
    opened
  rescue StandardError => error
    Rails.logger.error("[ElevenLabsHouseKey] recording a refusal failed: #{error.class}")
    false
  end

  # The house key just worked. Closes an open episode; otherwise one read.
  def succeeded!
    return unless Setting.instance.eleven_labs_house_refused_at

    Setting.transaction(requires_new: true) do
      row = Setting.lock.find(Setting.instance.id)
      row.update!(eleven_labs_house_refused_at: nil, eleven_labs_house_refusal_status: nil,
        eleven_labs_house_refusal_alerted_user_ids: []) if row.eleven_labs_house_refused_at
    end
  rescue StandardError => error
    Rails.logger.error("[ElevenLabsHouseKey] clearing a refusal failed: #{error.class}")
  end

  # A request on the house key that ElevenLabs answered (for a stream, the
  # status line: acceptance is the signal, as SpeechCharge counts it). A
  # billing refusal opens or keeps the
  # episode (a 4xx only; a 5xx is ElevenLabs's trouble whatever its body
  # says), a success closes it, and anything else (a bad file) is not
  # about the account's billing and leaves it as it is.
  def observe(code, body)
    code = code.to_i
    if (200..299).cover?(code)
      succeeded!
    elsif (400..499).cover?(code) && ElevenLabsRefusal.billing?(body)
      refused!(ElevenLabsRefusal.status(body))
    end
  end

end
