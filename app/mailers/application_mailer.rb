class ApplicationMailer < ActionMailer::Base

  default from: ENV.fetch("SOULSHOUSE_MAIL_FROM", "souls.house <hello@souls.house>")
  layout "mailer"

  class << self
    # Redact rendered message bodies on deliver.action_mailer instrumentation for
    # emails marked sensitive, so debug Action Mailer logs and notification
    # subscribers never record one-time credentials.
    def set_payload_for_mail(payload, mail)
      super
      payload[:mail] = "[FILTERED]" if mail.instance_variable_get(:@redact_delivery_log)
    end
  end

  private

  def redact_delivery_log!(message)
    message.instance_variable_set(:@redact_delivery_log, true)
  end

end
