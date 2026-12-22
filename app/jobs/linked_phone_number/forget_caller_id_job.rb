class LinkedPhoneNumber
  # A person removed a verified number: Twilio forgets it too, by its own id,
  # so a number verified again meanwhile is untouched.
  class ForgetCallerIdJob < ApplicationJob

    queue_as :default

    retry_on TwilioClient::Error, wait: :polynomially_longer, attempts: 8

    def perform(caller_id_sid)
      TwilioClient.new.delete_caller_id(caller_id_sid) if TwilioClient.configured?
    end

  end
end
