require "test_helper"

class ContactsControllerTest < ActionDispatch::IntegrationTest

  setup do
    Setting.instance.update!(contact_email: "operator@example.com")
  end

  def contact_params(**overrides)
    { contact: { name: "Ada Lovelace", email: "ada@example.com", message: "Does the app work offline?" }.merge(overrides) }
  end

  test "anyone can open the contact page" do
    get contact_path
    assert_response :success
    assert_equal "contact", inertia_component
    assert inertia_shared_props["available"]
  end

  test "a message is mailed to the contact address with the sender as reply-to, then thanks" do
    assert_emails 1 do
      post contact_path, params: contact_params
    end
    assert_redirected_to thanks_contact_path

    mail = ActionMailer::Base.deliveries.last
    assert_equal [ "operator@example.com" ], mail.to
    assert_equal [ "ada@example.com" ], mail.reply_to
    assert_equal "New message from the contact form", mail.subject
    assert_includes mail.text_part.body.to_s, "Does the app work offline?"

    follow_redirect!
    assert_response :success
    assert_equal "contact-thanks", inertia_component
  end

  test "the mail goes out within the request, so no job row holds the message" do
    assert_no_enqueued_jobs do
      post contact_path, params: contact_params
    end
  end

  test "a filled honeypot gets the same thanks and sends nothing" do
    assert_no_emails do
      post contact_path, params: contact_params.merge(website: "http://spam.example")
    end
    assert_redirected_to thanks_contact_path
  end

  test "a scalar contact param from a bot gets the form errors, not a 500" do
    assert_no_emails do
      post contact_path, params: { contact: "spam" }, headers: { "X-Inertia" => "true" }
    end
    assert_redirected_to contact_path

    assert_no_emails do
      post contact_path, params: { contact: "spam" }
    end
    assert_response :unprocessable_entity
    assert_includes plain_page.at_css("[role=alert]").text.squish, "Name: Name can't be blank"
  end

  test "an invalid message goes back to the form with its errors" do
    assert_no_emails do
      post contact_path, params: contact_params(email: "not-an-address", message: ""), headers: { "X-Inertia" => "true" }
    end
    assert_redirected_to contact_path
    follow_redirect!
    errors = inertia_shared_props["errors"]
    assert_equal "Email is invalid", errors["email"]
    assert_equal "Message can't be blank", errors["message"]
  end

  test "with no contact address the page says so and nothing is sent" do
    Setting.instance.update!(contact_email: "")

    get contact_path
    assert_not inertia_shared_props["available"]

    assert_no_emails do
      post contact_path, params: contact_params
    end
    assert_redirected_to contact_path
    assert_equal "The contact form isn't set up yet.", flash[:alert]
  end

  test "one address can send five messages an hour" do
    RateLimitStore.override = ActiveSupport::Cache::MemoryStore.new
    assert_emails 5 do
      5.times { post contact_path, params: contact_params }
    end
    assert_no_emails do
      post contact_path, params: contact_params
    end
    assert_redirected_to contact_path
    assert_equal "Too many messages from here. Try again later.", flash[:alert]
  ensure
    RateLimitStore.override = nil
  end

  test "a delivery failure says so instead of thanking" do
    ContactMailer.stub(:message_received, ->(**) { raise Net::SMTPServerBusy, "busy" }) do
      post contact_path, params: contact_params, headers: { "X-Inertia" => "true" }
    end
    assert_redirected_to contact_path
    assert_match "couldn't be sent", flash[:alert]
  end

  test "the message never reaches the request log" do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    assert_equal "[FILTERED]", filter.filter(contact_params)[:contact]
  end

  test "the footer, privacy policy and terms link to the contact page" do
    %w[app/frontend/lib/components/navigation/Footer.svelte app/frontend/pages/privacy.svelte
       app/frontend/pages/terms.svelte].each do |file|
      assert_includes Rails.root.join(file).read, 'href="/contact"', "#{file} has no link to /contact"
    end
  end

  # Without JavaScript the plain copy (plain_pages/_contact) is an ordinary form:
  # it has to carry its own authenticity token, post the same fields, and land
  # on a thanks page that can be read.
  test "the plain form posts without JavaScript, with forgery protection on" do
    with_forgery_protection do
      get contact_path
      form = plain_page.at_css("form[data-plain-contact-form]")
      assert form, "/contact has no plain form"
      assert_equal contact_path, form["action"]
      token = form.at_css("input[name='authenticity_token']")["value"]
      names = form.css("input, textarea").map { |field| field["name"] }
      assert_equal %w[authenticity_token contact[name] contact[email] contact[message] website], names

      assert_emails 1 do
        post form["action"], params: contact_params.merge(authenticity_token: token, website: "")
      end
      assert_redirected_to thanks_contact_path
      follow_redirect!
      assert_equal "Thanks, we'll reply by email.", plain_page.at_css("h1").text.squish
    end
  end

  test "a plain post that fails validation shows the errors, keeps what was typed, sets no-store, and still posts when fixed" do
    marker = "contact-draft-marker-validation-9f3a"
    raw_name = "  Ada   Lovelace  "
    tricky_message = "\n  First line (#{marker})\n  Literal </textarea><script>alert(1)</script>\n  Third line\n"

    with_forgery_protection do
      get contact_path
      first_token = plain_page.at_css("form[data-plain-contact-form] input[name='authenticity_token']")["value"]

      assert_no_emails do
        post contact_path, params: contact_params(name: raw_name, email: "not-an-address", message: tricky_message).merge(
          authenticity_token: first_token, website: ""
        )
      end

      assert_response :unprocessable_entity
      assert_equal "no-store", response.headers["Cache-Control"]
      assert_nil session[:inertia_errors]
      assert_not_includes session.to_hash.inspect, marker
      assert_not_includes flash.to_hash.inspect, marker
      assert_includes plain_page.at_css("[role=alert]").text.squish, "Email: Email is invalid"

      form = plain_page.at_css("form[data-plain-contact-form]")
      assert_equal raw_name, form.at_css("input[name='contact[name]']")["value"]
      assert_equal "not-an-address", form.at_css("input[name='contact[email]']")["value"]
      assert_equal tricky_message, form.at_css("textarea[name='contact[message]']").text
      assert_empty plain_page.css("script")

      retry_token = form.at_css("input[name='authenticity_token']")["value"]
      assert_emails 1 do
        post form["action"], params: {
          authenticity_token: retry_token,
          website: "",
          contact: {
            name: form.at_css("input[name='contact[name]']")["value"],
            email: "ada@example.com",
            message: form.at_css("textarea[name='contact[message]']").text
          }
        }
      end
      assert_redirected_to thanks_contact_path
      assert_includes ActionMailer::Base.deliveries.last.text_part.body.to_s, tricky_message.strip
    end
  end

  test "a plain post whose mail delivery fails keeps what was typed and sets no-store" do
    marker = "contact-draft-marker-smtp-7c2e"
    raw_name = "  Ada   Lovelace  "
    tricky_message = "\n  Paragraph one (#{marker})\n  </textarea><b>still inside textarea</b>\n  Paragraph two\n"

    ContactMailer.stub(:message_received, ->(**) { raise Net::SMTPServerBusy, "busy" }) do
      post contact_path, params: contact_params(name: raw_name, message: tricky_message)
    end

    assert_response :unprocessable_entity
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_not_includes session.to_hash.inspect, marker
    assert_not_includes flash.to_hash.inspect, marker
    assert_match "couldn't be sent", plain_page.at_css("[role=alert]").text.squish

    form = plain_page.at_css("form[data-plain-contact-form]")
    assert_equal raw_name, form.at_css("input[name='contact[name]']")["value"]
    assert_equal "ada@example.com", form.at_css("input[name='contact[email]']")["value"]
    assert_equal tricky_message, form.at_css("textarea[name='contact[message]']").text
    assert_empty plain_page.css("b")
  end

  test "the plain page has no address and no form when there is no contact address" do
    Setting.instance.update!(contact_email: "")
    get contact_path
    assert_nil plain_page.at_css("form")
    assert_includes plain_page.text.squish, "The contact form isn't set up on this house yet."
  end

  test "the plain page never prints the contact address" do
    get contact_path
    assert_not_includes response.body, "operator@example.com"
  end

  private

  def plain_page
    Nokogiri::HTML5(response.body).at_css("#plain-page")
  end

  def with_forgery_protection
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    yield
  ensure
    ActionController::Base.allow_forgery_protection = original
  end

end
