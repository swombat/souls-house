require "test_helper"

class ContactMailerTest < ActionMailer::TestCase

  test "goes to the operator, answers to the sender, and carries the message" do
    mail = ContactMailer.message_received(name: "Ada Lovelace", email: "ada@example.com",
      message: "Hello <there>\n\nSecond paragraph", to: "operator@example.com")

    assert_equal [ "operator@example.com" ], mail.to
    assert_equal [ "ada@example.com" ], mail.reply_to
    assert_equal "New message from the contact form", mail.subject
    assert_includes mail.text_part.body.to_s, "Ada Lovelace <ada@example.com> wrote through the contact form:"
    assert_includes mail.text_part.body.to_s, "Second paragraph"
    assert_includes mail.html_part.body.to_s, "Hello &lt;there&gt;"
  end

end
