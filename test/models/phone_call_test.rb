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

  # Twilio's times are whole seconds, so the asking is put on one.
  def asked_on_the_second
    @user.phone_calls.create!(kind: "test", to_number: "+34600333444", twilio_sid: "CA9", status: "queued",
      created_at: Time.current.change(usec: 0))
  end

  test "a busy signal at once: no ringing seen, and the end is Twilio's time, not the poll's" do
    call = asked_on_the_second
    assert_equal [ false, nil ], call.page_json.values_at(:saw_ringing, :ended_after)

    twilio_call("CA9", status: "busy", duration: "0", end_time: call.created_at + 1.second)
    travel(40.seconds) { call.refresh! }
    assert_equal [ "busy", false, 1 ], call.page_json.values_at(:status, :saw_ringing, :ended_after)
  end

  test "a call seen ringing stays seen ringing when a quick busy follows" do
    call = asked_on_the_second
    twilio_call("CA9", status: "ringing")
    call.refresh!
    twilio_call("CA9", status: "busy", duration: "0", end_time: call.created_at + 3.seconds)
    call.refresh!

    assert_equal [ "busy", true, 3 ], call.page_json.values_at(:status, :saw_ringing, :ended_after)
  end

  test "a finished call Twilio gives no end time for has none" do
    call = asked_on_the_second
    twilio_call("CA9", status: "busy", duration: "0")
    call.refresh!

    assert_equal [ "busy", nil ], call.page_json.values_at(:status, :ended_after)
  end

  test "a slow poll doesn't reopen a call another poll saw end" do
    call = @user.phone_calls.create!(kind: "test", to_number: "+34600333444", twilio_sid: "CA9", status: "ringing")
    slow = Object.new
    slow.define_singleton_method(:call) do |_sid|
      PhoneCall.find(call.id).update!(status: "completed", duration: 12, finished_at: Time.current)
      { "status" => "ringing" }
    end
    call.refresh!(client: slow)
    assert_equal [ "completed", 12 ], [ call.status, call.duration ]
    assert_equal "completed", call.reload.status
    assert call.finished_at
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

  test "calling is for members of accounts that have it, on a house with Twilio" do
    assert PhoneCall.available_to?(@user)
    TwilioClient.stub(:credentials, {}) { assert_not PhoneCall.available_to?(@user) }
    Account.update_all(phone_calls_enabled: false)
    assert_match(/isn't available to you/, refusal("+34600333444"))
  end

  test "deleting an account gives neither the number nor the house its limit back" do
    memberships(:team_member).update_columns(role: "owner")
    PhoneCall::PER_NUMBER.times { @user.phone_calls.create!(kind: "test", to_number: "+34600333444", from_number: "+34600111222") }
    old = @user.phone_calls.create!(kind: "test", to_number: "+34600333444", created_at: 25.hours.ago)
    (PhoneCall::PER_HOUSE - PhoneCall::PER_NUMBER).times { |i| @user.phone_calls.create!(kind: "test", to_number: "+3461#{i.to_s.rjust(7, "0")}") }

    UserDeletion.new(@user).call!(password: "password123", confirmation: "DELETE")

    assert_not PhoneCall.exists?(old.id)
    assert_equal [ [ nil, nil ] ], PhoneCall.pluck(:user_id, :linked_phone_number_id).uniq
    assert PhoneCall.all.none?(&:from_number)
    other = linked_number(users(:existing_user))
    call = ->(to) { PhoneCall.test!(linked_phone_number: other, to: to) }
    assert_match(/That number/, assert_raises(PhoneCall::Refused) { call.("+34600333444") }.message)
    assert_match(/This house/, assert_raises(PhoneCall::Refused) { call.("+34600333999") }.message)

    travel 25.hours do
      PhoneCall::PurgeJob.perform_now
      assert_equal 0, PhoneCall.count
    end
  end

  test "calls are kept for ninety days" do
    old, kept = [ 91, 89 ].map { |days| @user.phone_calls.create!(kind: "test", to_number: "+34600333444", created_at: days.days.ago) }
    PhoneCall::PurgeJob.perform_now
    assert_equal [ kept ], PhoneCall.where(id: [ old.id, kept.id ])
  end

  private

  def refusal(to)
    assert_raises(PhoneCall::Refused) { PhoneCall.test!(linked_phone_number: @number, to: to) }.message
  end

end
