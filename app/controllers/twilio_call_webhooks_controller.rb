# Twilio's status callback for one call, at an address only Twilio was given.
# The house has no auth token to check a signature with, so nothing here is
# trusted beyond the network's response code shown on the caller's own page.
class TwilioCallWebhooksController < ApplicationController

  skip_before_action :verify_authenticity_token
  skip_before_action :require_authentication

  def create
    call = PhoneCall.find_by(callback_token: params[:token].to_s)
    return head(:not_found) unless call

    call.record_codes!(sip_response_code: params["SipResponseCode"], error_code: params["ErrorCode"])
    head :no_content
  end

end
