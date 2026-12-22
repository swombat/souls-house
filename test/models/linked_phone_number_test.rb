require "test_helper"
require "support/fake_twilio"

class LinkedPhoneNumberTest < ActiveSupport::TestCase

  include FakeTwilio

  setup do
    @user = users(:user_1)
    @other = users(:existing_user)
    twilio_configured!
  end

  test "ringing a number shows its code, and the code typed in verifies it" do
    twilio_rings("+34600111222", code: "123456", sid: "CA1")

    number = LinkedPhoneNumber.link!(user: @user, number: "+34 600 111 222", label: " Mobile ")

    assert number.pending?
    assert_equal "Mobile", number.label
    assert_equal "123456", number.page_json[:code]
    assert_equal [ "verification", "queued", number ], PhoneCall.last.then { |call| [ call.kind, call.status, call.linked_phone_number ] }

    twilio_caller_ids("+34600111222", [])
    twilio_call("CA1", status: "in-progress")
    number.refresh!
    assert number.pending?

    twilio_caller_ids("+34600111222", [ "PN1" ])
    number.refresh!
    assert number.verified?
    assert_equal "PN1", number.caller_id_sid
    assert_nil number.page_json[:code]
    assert_nil number.validation_code
  end

  test "a call that ended without the code fails the number, once Twilio has had time to list it" do
    number = pending_number
    twilio_caller_ids(number.number, [])
    twilio_call("CA1", status: "completed", end_time: 5.seconds.ago)
    number.refresh!
    assert number.pending?

    twilio_call("CA1", status: "completed", end_time: 20.seconds.ago)
    number.refresh!
    assert_equal [ "failed", "wrong_code" ], [ number.status, number.failure ]
  end

  test "an unanswered call fails the number and it can be rung again" do
    number = pending_number
    twilio_caller_ids(number.number, [])
    twilio_call("CA1", status: "no-answer", end_time: 1.minute.ago)
    number.refresh!
    assert_equal "unanswered", number.failure

    twilio_rings(number.number, code: "222222", sid: "CA2")
    again = LinkedPhoneNumber.link!(user: @user, number: number.number)
    assert_equal number, again
    assert_equal [ "pending", "222222", nil ], [ again.status, again.validation_code, again.failure ]
  end

  test "a code runs out" do
    number = pending_number(requested_at: 11.minutes.ago)
    twilio_caller_ids(number.number, [])
    number.refresh!
    assert_equal "expired", number.failure
  end

  test "a page that read an older request does not settle a newer one" do
    stale = pending_number
    LinkedPhoneNumber.find(stale.id).update!(call_sid: "CA2", requested_at: Time.current, validation_code: "222222")
    twilio_caller_ids(stale.number, [])
    twilio_call("CA1", status: "no-answer", end_time: 1.minute.ago)

    stale.refresh!

    assert LinkedPhoneNumber.find(stale.id).pending?
  end

  test "a number someone else holds is refused and never rung" do
    linked_number(@other)

    error = assert_raises(LinkedPhoneNumber::Refused) { LinkedPhoneNumber.link!(user: @user, number: "+34600111222") }
    assert_match(/already linked/, error.message)
    assert_not_requested :post, /twilio/
    assert_equal 0, PhoneCall.count
    assert_not LinkedPhoneNumber.exists?(user: @user)
  end

  test "someone else's try that is over no longer holds the number" do
    theirs = pending_number(user: @other, requested_at: 11.minutes.ago)
    twilio_caller_ids(theirs.number, [])
    twilio_rings(theirs.number, code: "333333", sid: "CA3")

    assert LinkedPhoneNumber.link!(user: @user, number: theirs.number).pending?
    assert theirs.reload.failed?
  end

  test "already validated is not proof: the left-over caller ID goes and the number is rung" do
    stub_request(:post, "#{TWILIO}/OutgoingCallerIds.json")
      .to_return(twilio_error(400, 21450), twilio_json(call_sid: "CA1", validation_code: "123456"))
    twilio_caller_ids("+34600111222", [ "PNold" ])
    deleted = stub_request(:delete, "#{TWILIO}/OutgoingCallerIds/PNold.json").to_return(status: 204)

    number = LinkedPhoneNumber.link!(user: @user, number: "+34600111222")

    assert_requested deleted
    assert_equal [ "pending", "123456" ], [ number.status, number.validation_code ]

    # Twilio still lists the deleted one for a moment.
    twilio_call("CA1", status: "ringing")
    number.reload.refresh!
    assert number.pending?
    twilio_caller_ids("+34600111222", [ "PNold", "PNnew" ])
    number.refresh!
    assert_equal [ "verified", "PNnew" ], [ number.status, number.caller_id_sid ]
  end

  test "Twilio's refusal and Twilio's silence both fail the number, with the call on the ledger" do
    stub_request(:post, "#{TWILIO}/OutgoingCallerIds.json").to_return(twilio_error(400, 13224, "Invalid number"))
    number = LinkedPhoneNumber.link!(user: @user, number: "+34600111222")
    assert_equal "Invalid number", number.page_json[:failure]
    assert_equal [ "refused", "13224" ], PhoneCall.last.then { |call| [ call.status, call.error_code ] }

    stub_request(:post, "#{TWILIO}/OutgoingCallerIds.json").to_timeout
    number = LinkedPhoneNumber.link!(user: @user, number: "+34600111222")
    assert_equal "unreachable", number.failure
    assert_equal "unknown", PhoneCall.last.status
  end

  test "a number without a country code is refused" do
    [ "600111222", "", nil, "+34", "+34 600 abc 222", "112" ].each do |text|
      assert_raises(LinkedPhoneNumber::Refused, text.inspect) { LinkedPhoneNumber.link!(user: @user, number: text) }
    end
    assert_equal "+447700900123", PhoneNumberFormat.normalize("0044 (0)7700-900 123")
  end

  test "removing a verified number has Twilio forget it" do
    number = linked_number(@user)
    assert_enqueued_with(job: LinkedPhoneNumber::ForgetCallerIdJob, args: [ "PN1" ]) { number.destroy! }

    gone = stub_request(:delete, "#{TWILIO}/OutgoingCallerIds/PN1.json").to_return(twilio_error(404, 20404))
    LinkedPhoneNumber::ForgetCallerIdJob.perform_now("PN1")
    assert_requested gone
  end

  test "numbers are encrypted in the database" do
    linked_number(@user)
    raw = LinkedPhoneNumber.connection.select_value("SELECT number FROM linked_phone_numbers")
    assert_not_includes raw, "600111222"
  end

  private

  def pending_number(user: @user, requested_at: Time.current)
    user.linked_phone_numbers.create!(number: "+34600111222", status: "pending", call_sid: "CA1",
      validation_code: "123456", requested_at: requested_at)
  end

end
