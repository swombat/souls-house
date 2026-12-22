require "test_helper"
require "support/fake_twilio"

class PhoneCallTest < ActiveSupport::TestCase

  include FakeTwilio

  setup do
    @user = users(:user_1)
    twilio_configured!
    @number = linked_number(@user)
  end

  test "a test call shows the verified number and is followed to its end" do
    twilio_places(sid: "CA9")
    call = PhoneCall.test!(linked_phone_number: @number, to: "+34 600 333 444")

    assert_equal({ "From" => "+34600111222", "To" => "+34600333444", "TimeLimit" => "45" }, placed_call.slice("From", "To", "TimeLimit", "StatusCallback"))
    assert call.open?

    twilio_call("CA9", status: "completed", duration: "12", end_time: Time.current)
    call.refresh!
    assert_equal [ "completed", 12, false ], [ call.status, call.duration, call.open? ]
  end

  test "the message names the house, escaped" do
    Setting.instance.update!(site_name: "Ann & Bob <House>")
    twilio_places(sid: "CA9")
    PhoneCall.test!(linked_phone_number: @number, to: "+34600333444")
    spoken = Nokogiri::XML(placed_call["Twiml"], &:strict).text
    assert_includes spoken, "test call from Ann & Bob <House>"
  end

  test "an unverified number can't be shown" do
    @number.update!(status: "failed")
    assert_raises(PhoneCall::Refused) { PhoneCall.test!(linked_phone_number: @number, to: "+34600333444") }
    assert_not_requested :post, /twilio/
  end

  test "Twilio not knowing the number any more puts it back to unverified" do
    stub_request(:post, "#{TWILIO}/Calls.json").to_return(twilio_error(400, 21210))
    call = PhoneCall.test!(linked_phone_number: @number, to: "+34600333444")

    assert_equal [ "refused", "21210" ], [ call.status, call.error_code ]
    assert_equal [ "failed", "lapsed" ], @number.reload.then { |number| [ number.status, number.failure ] }
  end

  test "a call whose answer was lost is not placed again, and counts" do
    request = stub_request(:post, "#{TWILIO}/Calls.json").to_timeout
    call = PhoneCall.test!(linked_phone_number: @number, to: "+34600333444")

    assert_equal "unknown", call.status
    call.refresh!
    assert_requested request, times: 1
    assert_equal 1, PhoneCall.count
  end

  test "the limits: per number rung, per person, per house" do
    twilio_places(sid: "CA9")
    PhoneCall::PER_NUMBER.times { PhoneCall.test!(linked_phone_number: @number, to: "+34600333444") }
    assert_match(/That number/, refusal("+34600333444"))

    (PhoneCall::PER_PERSON - PhoneCall::PER_NUMBER).times { |i| PhoneCall.test!(linked_phone_number: @number, to: "+3460033350#{i}") }
    assert_match(/one person/, refusal("+34600333999"))

    PhoneCall.update_all(created_at: 25.hours.ago)
    others = users(:existing_user)
    PhoneCall::PER_HOUSE.times { |i| others.phone_calls.create!(kind: "test", to_number: "+3461#{i.to_s.rjust(7, "0")}") }
    assert_match(/This house/, refusal("+34600333444"))
  end

  test "switched off in Site Admin, nothing is rung" do
    Setting.instance.update!(phone_calls_enabled: false)
    assert_match(/isn't available/, refusal("+34600333444"))
    assert_not_requested :post, /twilio/
  end

  test "a house without Twilio has no calling" do
    TwilioClient.stub(:credentials, {}) { assert_not PhoneCall.available? }
  end

  test "old calls are cleared" do
    old = @user.phone_calls.create!(kind: "test", to_number: "+34600333444", created_at: 91.days.ago)
    twilio_places(sid: "CA9")
    PhoneCall.test!(linked_phone_number: @number, to: "+34600333444")
    assert_not PhoneCall.exists?(old.id)
  end

  private

  def refusal(to)
    assert_raises(PhoneCall::Refused) { PhoneCall.test!(linked_phone_number: @number, to: to) }.message
  end

end
