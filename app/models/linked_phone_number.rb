# A person's own phone number, verified so that calls from the house can show
# it. Twilio rings the number and the person types in the code the page shows.
#
# Twilio keeps one list of verified numbers for the whole house and doesn't
# know who verified which. So that list alone never proves a number is
# somebody's:
# - One person at a time can hold a number, pending or verified (a unique
#   index on the held number).
# - Every attempt gives Twilio a fresh random name, which the caller ID keeps.
#   Only one with this attempt's name proves this attempt: a number can be
#   removed while Twilio is still ringing it, and that call may succeed while
#   someone else is trying.
# - "Already validated" is never read as proof. The name is signed with this
#   house's own key, so a caller ID left over from an abandoned attempt here
#   can be told apart: nobody holds it, so it is deleted and the person passes
#   the code like anyone else. One this house didn't make is left alone.
class LinkedPhoneNumber < ApplicationRecord

  include ObfuscatesId

  class Refused < StandardError; end

  STATUSES = %w[pending verified failed].freeze
  PER_PERSON = 10
  CODE_LIFETIME = 10.minutes
  # A request cut off before Twilio answered.
  LOST_AFTER = 1.minute
  # Twilio lists the caller ID around the time the call ends, so a finished
  # call only counts as a failure a little later.
  SETTLE = 15.seconds

  ATTEMPT_NAME = /\Alinked ([0-9a-f]{16}) ([0-9a-f]{32})\z/

  FAILURES = {
    "foreign" => "Twilio already has this number for something else. Ask whoever runs this house.",
    "unmatched" => "Twilio verified this number, but not from this attempt, so it doesn't count. Try again.",
    "expired" => "The code ran out before it was typed in.",
    "unanswered" => "The call wasn't answered.",
    "wrong_code" => "The call ended without the right code.",
    "unreachable" => "Twilio didn't answer, so the number wasn't verified. Try again.",
    "lapsed" => "Twilio no longer has this number as verified. Verify it again."
  }.freeze

  belongs_to :user
  has_many :phone_calls, dependent: :nullify

  encrypts :number, deterministic: true
  encrypts :validation_code

  normalizes :label, with: ->(label) { label.strip.presence }
  validates :label, length: { maximum: 60 }
  validates :status, inclusion: { in: STATUSES }
  validates :number, format: { with: PhoneNumberFormat::E164 }

  after_destroy_commit -> { ForgetCallerIdJob.perform_later(caller_id_sid) }, if: :caller_id_sid

  STATUSES.each { |name| define_method(:"#{name}?") { status == name } }

  class << self

    # Adds the number, or takes up a failed one again, and has Twilio ring it.
    def link!(user:, number:, label: nil, client: TwilioClient.new)
      raise Refused, PhoneCall::UNAVAILABLE unless PhoneCall.available_to?(user)

      number = PhoneNumberFormat.normalize(number) or raise Refused, PhoneNumberFormat::HELP
      release_stale_hold(number, client)

      # Read and claimed under the admission lock, so that a double submit
      # rings once.
      call = PhoneCall.admit!(user: user, kind: "verification", to: number) { claim!(user, number, label) }
      record = call.linked_phone_number
      record.ring!(call, client)
      record
    rescue ActiveRecord::RecordNotUnique
      raise Refused, "Someone on this house has already linked that number."
    rescue PhoneCall::Refused => error
      raise Refused, error.message
    end

    # Whether this house gave the name to an attempt at this number. The other
    # houses and tools on the same Twilio account have other keys.
    def our_attempt_name?(name, number)
      nonce, signature = ATTEMPT_NAME.match(name.to_s)&.captures
      nonce.present? && ActiveSupport::SecurityUtils.secure_compare(signature, sign(nonce, number))
    end

    def new_attempt_name(number)
      nonce = SecureRandom.hex(8)
      "linked #{nonce} #{sign(nonce, number)}"
    end

    private

    def claim!(user, number, label)
      record = user.linked_phone_numbers.find_or_initialize_by(number: number)
      raise Refused, "That number is already verified." if record.verified?
      raise Refused, "That number is being called already." if record.pending? && record.persisted?
      raise Refused, "#{PER_PERSON} numbers is the most one person can link." if record.new_record? && user.linked_phone_numbers.count >= PER_PERSON

      record.assign_attributes(status: "pending", failure: nil, validation_code: nil, call_sid: nil, caller_id_sid: nil,
        verified_at: nil, requested_at: Time.current, attempt_name: new_attempt_name(number))
      record.label = label if label.present?
      raise Refused, record.errors.full_messages.to_sentence unless record.valid?

      record.tap(&:save!)
    end

    def sign(nonce, number)
      key = Rails.application.key_generator.generate_key("linked-phone-number-attempt", 32)
      OpenSSL::HMAC.hexdigest("SHA256", key, "#{nonce} #{number}").first(32)
    end

    # Someone else's pending row may be over without anyone having looked.
    def release_stale_hold(number, client)
      where(status: "pending").find_by(number: number)&.refresh!(client: client)
    end

  end

  def ring!(call, client)
    answer = ask_twilio(client)
    call.update!(twilio_sid: answer["call_sid"], status: "queued")
    update!(validation_code: answer["validation_code"], call_sid: answer["call_sid"])
  rescue TwilioClient::Unreachable => error
    call.lost!(error)
    fail!("unreachable")
  rescue TwilioClient::Error => error
    call.refused!(error)
    fail!(error.code == TwilioClient::ALREADY_VALIDATED ? "foreign" : error.message.to_s.first(250))
  end

  def refresh!(client: TwilioClient.new)
    return unless pending?
    return (fail!("unreachable") if requested_at < LOST_AFTER.ago) if call_sid.nil?

    listed = client.caller_ids(number)
    if (proof = listed.find { |caller_id| caller_id[:friendly_name] == attempt_name })
      settle!(status: "verified", caller_id_sid: proof[:sid], verified_at: Time.current, validation_code: nil)
    elsif (reason = failure_reason(client))
      fail!(reason == "wrong_code" && listed.any? ? "unmatched" : reason)
    end
  rescue TwilioClient::Error => error
    Rails.logger.warn("[LinkedPhoneNumber] refresh failed: #{error.class} #{error.code}")
    fail!("expired") if requested_at < CODE_LIFETIME.ago && !error.is_a?(TwilioClient::Unreachable)
  end

  # Twilio refused to show this number: it isn't verified there any more.
  def lapse!
    update!(status: "failed", failure: "lapsed", caller_id_sid: nil, verified_at: nil)
  end

  def page_json
    { id: to_param, number: number, label: label, status: status, code: (validation_code if pending?),
      failure: (FAILURES.fetch(failure, failure) if failed?), verified_at: verified_at&.iso8601 }
  end

  private

  def ask_twilio(client)
    client.request_validation(number, friendly_name: attempt_name)
  rescue TwilioClient::Error => error
    raise unless error.code == TwilioClient::ALREADY_VALIDATED

    # This row holds the number, so no verified row owns a caller ID for it.
    left_over = client.caller_ids(number)
    raise unless left_over.any? && left_over.all? { |caller_id| self.class.our_attempt_name?(caller_id[:friendly_name], number) }

    left_over.each { |caller_id| client.delete_caller_id(caller_id[:sid]) }
    client.request_validation(number, friendly_name: attempt_name)
  end

  def failure_reason(client)
    return "expired" if requested_at < CODE_LIFETIME.ago

    call = client.call(call_sid)
    return unless PhoneCall::FINISHED.include?(call["status"])
    ended = Time.zone.parse(call["end_time"].to_s) || requested_at
    return if ended > SETTLE.ago

    call["status"] == "completed" ? "wrong_code" : "unanswered"
  rescue TwilioClient::NotFound
    nil
  end

  def fail!(reason)
    settle!(status: "failed", failure: reason, validation_code: nil)
  end

  # Only the request this copy was read for: a page left open must not settle
  # a newer one.
  def settle!(attributes)
    asked = [ requested_at, call_sid ]
    with_lock do
      update!(attributes) if pending? && [ requested_at, call_sid ] == asked
    end
  rescue ActiveRecord::RecordNotFound
    nil # removed meanwhile
  end

end
