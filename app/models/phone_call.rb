# One call the house asked Twilio for: ringing a number to verify it, or a
# test call that shows a verified number. The row is written before Twilio is
# asked, so a call whose answer was lost still counts against the limits, and
# it is never tried again by itself.
#
# These calls ring real phones on the house's money, and the person asking
# chooses the number, so the limits are the brake on abuse and cost.
class PhoneCall < ApplicationRecord

  include ObfuscatesId

  class Refused < StandardError; end

  WINDOW = 24.hours
  PER_PERSON = 12
  PER_NUMBER = 5
  PER_HOUSE = 60
  # Rows hold other people's numbers; they go after this (PurgeJob).
  KEPT_FOR = 90.days
  UNAVAILABLE = "Calling isn't available to you on this house.".freeze
  # Advisory lock namespace ("call" in ASCII): the limits are counted and the
  # row written one at a time.
  LOCK = 1_667_329_132

  KINDS = %w[verification test].freeze
  FINISHED = %w[completed busy failed no-answer canceled].freeze
  # requested: written, no answer from Twilio yet. refused: Twilio said no.
  # unknown: Twilio never answered, so it may have rung.
  STATUSES = (%w[requested queued initiated ringing in-progress refused unknown] + FINISHED).freeze
  # silent: the phone never rang. A busy signal doesn't say whether the phone
  # was engaged or a network turned the call away, so the person says.
  DISPLAYED = %w[mine other hidden unsure silent].freeze
  # What Twilio reports once the far end has said the phone is ringing.
  SIGNS_OF_RINGING = %w[ringing in-progress].freeze

  RING_SECONDS = 30
  LONGEST_SECONDS = 45
  # The network's own code comes on a callback just after the call ends.
  CALLBACK_GRACE = 15.seconds

  belongs_to :user, optional: true # none once the person deleted their account
  belongs_to :linked_phone_number, optional: true

  encrypts :to_number, deterministic: true
  encrypts :from_number
  has_secure_token :callback_token, length: 40

  validates :kind, inclusion: { in: KINDS }
  validates :status, inclusion: { in: STATUSES }
  validates :displayed, inclusion: { in: DISPLAYED }, allow_nil: true

  class << self

    def available?
      TwilioClient.configured? && Setting.instance.phone_calls_enabled?
    end

    # Calls are on the house's money, so a site admin gives them to accounts
    # one at a time; a confirmed member of one has them.
    def available_to?(user)
      available? && user.confirmed_accounts.exists?(phone_calls_enabled: true)
    end

    # The person's account is being deleted. What says who they were goes now;
    # the last day's rows stay, ownerless, so deleting an account never hands
    # back a number's or the house's limit.
    def disown!(user)
      calls = where(user: user)
      calls.where(created_at: ...WINDOW.ago).delete_all
      calls.update_all(user_id: nil, linked_phone_number_id: nil, from_number: nil, displayed: nil,
        twilio_sid: nil, error_message: nil, updated_at: Time.current)
    end

    def purge!
      where(created_at: ...KEPT_FOR.ago).or(where(user_id: nil, created_at: ...WINDOW.ago)).delete_all
    end

    # Writes the row for a call about to be asked for, or refuses. The block
    # says which linked number it is for: it runs once admitted, under the
    # lock, and commits with the row.
    def admit!(user:, kind:, to:, from: nil)
      raise Refused, UNAVAILABLE unless available_to?(user)

      transaction do
        connection.execute("SELECT pg_advisory_xact_lock(#{LOCK})")
        recent = where(created_at: WINDOW.ago..)
        raise Refused, "That's #{PER_PERSON} calls in a day, the most one person can make here. Try again tomorrow." if recent.where(user: user).count >= PER_PERSON
        raise Refused, "That number has been called #{PER_NUMBER} times in a day. Try again tomorrow." if recent.where(to_number: to).count >= PER_NUMBER
        raise Refused, "This house has made all the calls it allows in a day. Try again tomorrow." if recent.count >= PER_HOUSE

        create!(user: user, kind: kind, to_number: to, from_number: from, linked_phone_number: yield)
      end
    end

    # A short call with a fixed message that shows the person's own verified
    # number. The number shown is read from the record, never from a request.
    def test!(linked_phone_number:, to:, client: TwilioClient.new)
      to = PhoneNumberFormat.normalize(to) or raise Refused, PhoneNumberFormat::HELP
      raise Refused, "Call a different phone from the one you're calling as." if to == linked_phone_number.number

      call = admit!(user: linked_phone_number.user, kind: "test", to: to, from: linked_phone_number.number) do
        raise Refused, "That number isn't verified yet." unless linked_phone_number.reload.verified?
        linked_phone_number
      end
      call.place!(client)
      call
    end

  end

  def place!(client)
    answer = client.create_call(from: from_number, to: to_number, twiml: test_message, timeout: RING_SECONDS,
      time_limit: LONGEST_SECONDS, status_callback: callback_url)
    update!(twilio_sid: answer["sid"], status: known_status(answer["status"]) || "queued")
  rescue TwilioClient::Unreachable => error
    lost!(error)
  rescue TwilioClient::Error => error
    refused!(error)
    linked_phone_number&.lapse! if error.code == TwilioClient::UNVERIFIED_CALLER
  end

  def refused!(error)
    update!(status: "refused", error_code: error.code, error_message: error.message.to_s.first(250), finished_at: Time.current)
  end

  def lost!(error)
    update!(status: "unknown", error_message: error.message.to_s.first(250), finished_at: Time.current)
  end

  # Asks Twilio how the call is going. Leaves the row as it was if Twilio
  # doesn't say.
  def refresh!(client: TwilioClient.new)
    return if finished_at || twilio_sid.blank?

    answer = client.call(twilio_sid)
    now = known_status(answer["status"]) or return
    with_lock do
      # A slower answer never reopens a call another poll saw end.
      next if finished_at
      over = FINISHED.include?(now)
      update!(status: now, duration: answer["duration"].presence, finished_at: (Time.current if over),
        saw_ringing: saw_ringing || SIGNS_OF_RINGING.include?(now), ended_at: (Time.zone.parse(answer["end_time"].to_s) if over))
    end
  rescue TwilioClient::Error => error
    Rails.logger.warn("[PhoneCall] refresh failed: #{error.class} #{error.code}")
  end

  # From the callback. It proves nothing but that the caller knows the
  # address, so it only fills in the two codes the REST API doesn't return.
  def record_codes!(sip_response_code:, error_code:)
    self.sip_response_code ||= sip_response_code.to_s[/\A[1-6]\d\d\z/]
    self.error_code ||= error_code.to_s[/\A\d{5}\z/]
    save! if changed?
  end

  # Whether the page should keep asking.
  def open?
    return twilio_sid.present? if finished_at.nil?

    twilio_sid.present? && kind == "test" && sip_response_code.nil? && callback_url.present? && finished_at > CALLBACK_GRACE.ago
  end

  def page_json
    { id: to_param, to: to_number, from: from_number, status: status, duration: duration,
      sip_response_code: sip_response_code, error_code: error_code, error_message: error_message,
      displayed: displayed, open: open?, saw_ringing: saw_ringing, ended_after: ended_after,
      created_at: created_at.iso8601 }
  end

  # Seconds from asking to the end Twilio reports; nil when it reported none.
  # finished_at won't do: it is when a poll noticed, however late.
  def ended_after = ended_at && [ (ended_at - created_at).round, 0 ].max

  private

  def known_status(status) = STATUSES.find { |known| known == status }

  # Says who is calling and that nothing is wanted, in both languages.
  def test_message
    house = CGI.escapeHTML(Setting.instance.site_name)
    <<~XML.squish
      <Response><Pause length="1"/>
      <Say language="en-GB">Hello. This is an automated test call from #{house}, to check which number your phone is showing. There is nothing you need to do. Goodbye.</Say>
      <Say language="es-ES">Hola. Esta es una llamada automática de prueba de #{house}, para comprobar qué número muestra su teléfono. No tiene que hacer nada. Adiós.</Say>
      </Response>
    XML
  end

  # Twilio can only reach a house with a public https address.
  def callback_url
    return unless Rails.env.production?

    Rails.application.routes.url_helpers.twilio_call_webhook_url(callback_token, protocol: "https",
      **Rails.application.config.action_mailer.default_url_options)
  end

end
