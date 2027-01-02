require "test_helper"

# Messages::BaseController finds a message from its id alone, with no account
# in the URL, for every button on a resident's message. Who it finds it for is
# tested here once, through all four of them.
class Messages::MessageAccessTest < ActionDispatch::IntegrationTest

  setup do
    Setting.instance.update!(allow_chats: true, voice_mode_scope: "account_choice")
    @account = accounts(:team_account)
    @account.update!(voice_mode_enabled: true)
    @owner = @account.memberships.find_by!(role: "owner").user
    @member = @account.memberships.find_by!(role: "member").user
    @agent = @account.agents.create!(name: "Speaker", system_prompt: "Test", runtime: "external", model_id: "openrouter/auto")
  end

  # A reply by the resident in the member's conversation.
  def reply_in(**attributes)
    chat = @account.chats.create_with_message!({ title: "Garden", manual_responses: true, **attributes },
      user: @member, agent_ids: [ @agent.id ], automatic_response: false)
    chat.messages.create!(role: "assistant", agent: @agent, content: "quince jelly", suppress_automatic_dispatch: true)
  end

  # What each button answers: text to read, streamed speech, Listen, fresh start.
  def answers(message)
    [
      -> { get message_speech_text_path(message), as: :json },
      -> { get message_speech_path(message), as: :json },
      -> { post message_voice_path(message), as: :json },
      -> { post message_safeguard_reset_path(message), as: :json }
    ].map do |request|
      request.call
      response.status
    end
  end

  # Found: the text is read; Phonon refuses the two ElevenLabs doors; and an
  # ordinary reply has no label to start afresh from.
  FOUND = [ 200, 409, 409, 422 ].freeze
  NOT_FOUND = [ 404 ] * 4

  test "a confirmed member reaches it; an unconfirmed one and someone outside the account do not" do
    message = reply_in
    sign_in @owner
    assert_equal FOUND, answers(message)

    @account.memberships.find_by!(user: @owner).update_columns(confirmed_at: nil)
    assert_equal NOT_FOUND, answers(message)

    sign_in users(:regular_user)
    assert_equal NOT_FOUND, answers(message)
  end

  test "a private conversation is closed to the account's owner and a site admin who aren't in it" do
    message = reply_in(private: true)
    sign_in @member
    assert_equal FOUND, answers(message)

    [ @owner, users(:site_admin_user) ].each do |outsider|
      sign_in outsider
      assert_equal NOT_FOUND, answers(message), outsider.email_address
    end
  end

  test "a site admin reaches an open conversation in an account they don't belong to" do
    sign_in users(:site_admin_user)
    assert_equal FOUND, answers(reply_in)
  end

  test "a deleted message is gone, and so is everything when chats are off" do
    message = reply_in
    sign_in @member
    Setting.instance.update!(allow_chats: false)
    assert_equal [ 302 ] * 4, answers(message)

    Setting.instance.update!(allow_chats: true)
    message.discard!
    assert_equal NOT_FOUND, answers(message)
  end

end
