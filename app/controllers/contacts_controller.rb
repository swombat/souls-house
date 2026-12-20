# The public contact page (/contact): a short form whose message goes by email
# to the house operator (Setting#contact_email), with the sender as reply-to.
# The app stores none of it: the mail goes out within the request, so no job
# row holds it, and the params (under `contact`) and the delivery log are
# filtered. A hidden honeypot field and a per-IP limit keep the form from
# becoming a spam relay.
class ContactsController < ApplicationController

  allow_unauthenticated_access

  # The field a person never sees and a form-filling bot usually fills.
  HONEYPOT = :website

  rate_limit to: 5, within: 1.hour, only: :create, store: RateLimitStore, scope: "contact-form",
    with: -> { redirect_to contact_path, alert: "Too many messages from here. Try again later." }

  def show
    @link_preview = LinkPreview.for(:contact)
    # The form again in plain HTML, posting here without JavaScript. Errors from
    # a plain post come back the way Inertia's do, in the session.
    plain_page :contact, available: recipient.present?, errors: session[:inertia_errors].to_h, alert: flash[:alert]
    render inertia: "contact", props: { available: recipient.present? }
  end

  def create
    # A bot gets the same answer a person does, and nothing is sent.
    return redirect_to thanks_contact_path if params[HONEYPOT].present?
    return redirect_to contact_path, alert: "The contact form isn't set up yet." if recipient.blank?

    contact = ContactMessage.new(contact_params)
    if contact.valid?
      send_message(contact)
    else
      redirect_to contact_path, inertia: { errors: contact.errors.to_hash(true).transform_values(&:to_sentence) }
    end
  end

  def thanks
    @link_preview = LinkPreview.for(:contact)
    plain_page :contact_thanks
    render inertia: "contact-thanks"
  end

  private

  def send_message(contact)
    ContactMailer.message_received(**contact.attributes.symbolize_keys, to: recipient).deliver_now
    redirect_to thanks_contact_path
  rescue StandardError => e
    Rails.error.report(e, context: { controller: "contacts" })
    redirect_to contact_path, alert: "Your message couldn't be sent just now. Please try again in a few minutes."
  end

  # A scalar `contact=...` from a bot gets the validation errors, not a 500.
  def contact_params
    submitted = params[:contact]
    return {} unless submitted.is_a?(ActionController::Parameters)

    submitted.permit(:name, :email, :message)
  end

  def recipient
    Setting.instance.contact_email
  end

end
