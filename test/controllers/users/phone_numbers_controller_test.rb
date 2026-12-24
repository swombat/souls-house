require "test_helper"
require "support/fake_twilio"

class Users::PhoneNumbersControllerTest < ActionDispatch::IntegrationTest

  include FakeTwilio

  setup do
    @user = users(:user_1)
    @other = users(:existing_user)
    twilio_configured!
    post login_path, params: { email_address: @user.email_address, password: "password123" }
  end

  test "linking a number and seeing its code" do
    twilio_rings("+34600111222", code: "123456", sid: "CA1")
    post user_phone_numbers_path, params: { number: "+34 600 111 222", label: "Mobile" }
    assert_redirected_to user_phone_numbers_path

    twilio_caller_ids("+34600111222")
    twilio_call("CA1", status: "ringing")
    get user_phone_numbers_path

    assert_equal "user/phone_numbers", inertia_component
    entry = inertia_shared_props["numbers"].sole
    assert_equal [ "+34600111222", "Mobile", "pending", "123456" ], entry.values_at("number", "label", "status", "code")
    assert AuditLog.exists?(action: "link_phone_number", user: @user)
  end

  test "a refusal is said" do
    post user_phone_numbers_path, params: { number: "600111222" }
    assert_equal PhoneNumberFormat::HELP, flash[:alert]
  end

  test "only your own numbers and calls are listed, renamed or removed" do
    theirs = linked_number(@other)
    get user_phone_numbers_path
    assert_empty inertia_shared_props["numbers"]

    patch user_phone_number_path(theirs), params: { label: "x" }
    assert_response :not_found
    delete user_phone_number_path(theirs)
    assert_response :not_found
    assert LinkedPhoneNumber.exists?(theirs.id)
  end

  test "someone else's number can't be called from" do
    theirs = linked_number(@other)
    post user_phone_calls_path, params: { phone_number_id: theirs.to_param, to: "+34600333444" }
    assert_response :not_found
    assert_not_requested :post, /twilio/
  end

  test "the number shown comes from the record, whatever the request says" do
    mine = linked_number(@user)
    twilio_places(sid: "CA9")
    post user_phone_calls_path, params: { phone_number_id: mine.to_param, to: "+34600333444", from: "+34999999999", from_number: "+34999999999" }

    assert_redirected_to user_phone_numbers_path
    assert_equal "+34600111222", placed_call["From"]
  end

  test "saying what the other phone showed" do
    call = @user.phone_calls.create!(kind: "test", to_number: "+34600333444", status: "completed", finished_at: 1.hour.ago)
    patch user_phone_call_path(call), params: { displayed: "other" }
    assert_equal "other", call.reload.displayed
    patch user_phone_call_path(call), params: { displayed: "silent" }
    assert_equal "silent", call.reload.displayed
    patch user_phone_call_path(call), params: { displayed: "nonsense" }
    assert_response :unprocessable_entity
  end

  test "with calling off, the page asks Twilio nothing" do
    @user.linked_phone_numbers.create!(number: "+34600111222", status: "pending", call_sid: "CA1", requested_at: Time.current)
    @user.phone_calls.create!(kind: "test", to_number: "+34600333444", twilio_sid: "CA9", status: "ringing")
    Account.update_all(phone_calls_enabled: false)

    get user_phone_numbers_path

    assert_response :success
    assert_not inertia_shared_props["available"]
    assert_not_requested :any, /twilio/
  end

  test "a site admin switches an account's calling on; nobody else can" do
    account = accounts(:team_account)
    account.update!(phone_calls_enabled: false)
    patch phone_calls_admin_account_path(account), params: { account: { phone_calls_enabled: true } }
    assert_not account.reload.phone_calls_enabled?

    post login_path, params: { email_address: users(:site_admin_user).email_address, password: "password123" }
    patch phone_calls_admin_account_path(account), params: { account: { phone_calls_enabled: true } }
    assert account.reload.phone_calls_enabled?
    assert AuditLog.exists?(action: "admin_update_phone_calls")
  end

  test "signed out, there is nothing here" do
    delete logout_path
    get user_phone_numbers_path
    assert_redirected_to login_path
  end

  test "Twilio being down still shows the page" do
    @user.linked_phone_numbers.create!(number: "+34600111222", status: "pending", call_sid: "CA1", requested_at: Time.current)
    stub_request(:get, /twilio/).to_timeout
    get user_phone_numbers_path
    assert_response :success
    assert_equal "pending", inertia_shared_props["numbers"].sole["status"]
  end

  test "Twilio's callback fills in the codes for the call whose address it knows" do
    call = @user.phone_calls.create!(kind: "test", to_number: "+34600333444", status: "failed", finished_at: Time.current)
    post twilio_call_webhook_path("wrong"), params: { "SipResponseCode" => "603" }
    assert_response :not_found

    post twilio_call_webhook_path(call.callback_token), params: { "SipResponseCode" => "603", "ErrorCode" => "<b>", "CallStatus" => "completed" }
    assert_response :no_content
    assert_equal [ "603", nil, "failed" ], call.reload.then { |row| [ row.sip_response_code, row.error_code, row.status ] }
  end

  test "deleting the account removes the numbers and calls" do
    memberships(:team_member).update_columns(role: "owner")
    linked_number(@user)
    @user.phone_calls.create!(kind: "test", to_number: "+34600333444", created_at: 2.days.ago)

    post user_deletion_path, params: { password: "password123", confirmation: "DELETE" }

    assert @user.reload.deleted?
    assert_empty @user.linked_phone_numbers.reload
    assert_empty @user.phone_calls.reload
    assert_enqueued_with(job: LinkedPhoneNumber::ForgetCallerIdJob, args: [ "PN1" ])
  end

end
