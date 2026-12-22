require "webmock/minitest"

# Twilio's REST answers, for tests. Nothing here reaches Twilio.
module FakeTwilio

  TWILIO = "https://api.twilio.com/2010-04-01/Accounts/ACtest".freeze
  CREDENTIALS = { account_sid: "ACtest", api_key_sid: "SKtest", api_key_secret: "secret" }.freeze

  def before_setup
    @real_twilio_credentials = TwilioClient.method(:credentials)
    super
  end

  def after_teardown
    TwilioClient.define_singleton_method(:credentials, @real_twilio_credentials)
    super
  end

  def twilio_configured!
    TwilioClient.define_singleton_method(:credentials) { CREDENTIALS }
    Account.update_all(phone_calls_enabled: true)
  end

  def linked_number(user, number: "+34600111222")
    user.linked_phone_numbers.create!(number: number, status: "verified", caller_id_sid: "PN1",
      requested_at: Time.current, verified_at: Time.current)
  end

  def twilio_rings(number, code:, sid:)
    stub_request(:post, "#{TWILIO}/OutgoingCallerIds.json").with(body: hash_including("PhoneNumber" => number))
      .to_return(twilio_json(call_sid: sid, validation_code: code, phone_number: number))
  end

  # caller_ids: { sid => friendly name }
  def twilio_caller_ids(number, caller_ids = {})
    stub_request(:get, "#{TWILIO}/OutgoingCallerIds.json").with(query: { "PhoneNumber" => number })
      .to_return(twilio_json(outgoing_caller_ids: caller_ids.map { |sid, name| { sid: sid, phone_number: number, friendly_name: name } }))
  end

  def twilio_places(sid:)
    stub_request(:post, "#{TWILIO}/Calls.json").to_return(twilio_json({ sid: sid, status: "queued" }, status: 201))
  end

  def twilio_call(sid, status:, duration: nil, end_time: nil)
    stub_request(:get, "#{TWILIO}/Calls/#{sid}.json")
      .to_return(twilio_json({ sid: sid, status: status, duration: duration, end_time: end_time&.utc&.rfc2822 }))
  end

  # The form fields of the one call placed.
  def placed_call
    forms = []
    assert_requested(:post, "#{TWILIO}/Calls.json", times: 1) { |request| forms << URI.decode_www_form(request.body).to_h }
    forms.first
  end

  def twilio_json(body = nil, status: 200, **fields)
    { status: status, body: (body || fields).to_json, headers: { "Content-Type" => "application/json" } }
  end

  def twilio_error(status, code, message = "Refused")
    twilio_json({ code: code, message: message, status: status }, status: status)
  end

end
