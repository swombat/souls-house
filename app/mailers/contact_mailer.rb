class ContactMailer < ApplicationMailer

  # To the house operator (Setting#contact_email), with the sender as
  # reply-to so answering it answers them.
  def message_received(name:, email:, message:, to:)
    @name = name
    @email = email
    @message = message

    mail(
      to: to,
      reply_to: email_address_with_name(email, name),
      subject: "Contact form: #{name.truncate(60)}"
    ).tap { |mail| redact_delivery_log!(mail) }
  end

end
