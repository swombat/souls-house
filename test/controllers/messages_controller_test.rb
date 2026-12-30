require "test_helper"

class MessagesControllerTest < ActionDispatch::IntegrationTest

  setup do
    # Ensure chats feature is enabled
    Setting.instance.update!(allow_chats: true)

    @user = users(:user_1)
    @account = accounts(:personal_account)
    @account.update!(use_system_ai_credentials: false, openrouter_api_key: "test-only-router")
    @chat = @account.chats.create!(
      model_id: "openrouter/auto",
      title: "Test Conversation"
    )

    # Sign in user
    post login_path, params: {
      email_address: @user.email_address,
      password: "password123"
    }
    assert_redirected_to root_path
  end

  test "index catches up handoff receipts for named messages in this room only, within a bound" do
    lume = @account.agents.create!(name: "Lume", system_prompt: "Test", runtime: "external")
    mira = @account.agents.create!(name: "Mira", system_prompt: "Test", runtime: "external")
    @chat.agents << [ lume, mira ]
    @chat.update!(manual_responses: true)
    message = @chat.messages.create!(role: "assistant", agent: lume, content: "@Mira ready", handoff_recipient_ids: [])
    handoff = message.handoffs.sole
    elsewhere = @account.chats.new(model_id: "openrouter/auto", title: "Elsewhere", manual_responses: true)
    elsewhere.agents = [ lume, mira ]
    elsewhere.save!
    foreign = elsewhere.messages.create!(role: "assistant", agent: lume, content: "@Mira there", handoff_recipient_ids: [])

    get account_chat_messages_path(@account, @chat, receipts_for: [ message.to_param, foreign.to_param, "not-an-id" ].join(",")), as: :json
    assert_response :success
    receipts = response.parsed_body["receipts"]
    assert_equal [ message.to_param ], receipts.keys
    assert_equal "queued", receipts[message.to_param]["handoff_receipts"].sole["state"]
    version = receipts[message.to_param]["handoff_receipts_version"]
    assert_equal message.reload.handoff_receipts_version, version

    travel 1.second do
      handoff.update!(status: "delivered", delivered_at: Time.current)
    end
    get account_chat_messages_path(@account, @chat, receipts_for: message.to_param), as: :json
    entry = response.parsed_body.dig("receipts", message.to_param)
    assert_equal "delivered", entry["handoff_receipts"].sole["state"]
    assert_operator entry["handoff_receipts_version"], :>, version

    # Ids past the bound are ignored, so a page can't ask for a whole history.
    padding = Array.new(MessagesController::RECEIPTS_LIMIT) { "not-an-id" }
    get account_chat_messages_path(@account, @chat, receipts_for: [ *padding, message.to_param ].join(",")), as: :json
    assert_equal({}, response.parsed_body["receipts"])
  end

  test "token telemetry on older messages is for site admins only" do
    message = @chat.messages.create!(role: "assistant", content: "Measured", model_id_string: "anthropic/claude-opus-4-6",
      input_tokens: 200, output_tokens: 50, cached_tokens: 150)

    get account_chat_messages_path(@account, @chat), as: :json

    row = response.parsed_body["messages"].find { |candidate| candidate["id"] == message.to_param }
    assert_nil row["ruby_llm_telemetry"]
  end

  test "index includes estimated interaction costs for paginated messages" do
    agent = agents(:research_assistant)
    started_at = 1.minute.ago
    message = @chat.messages.create!(
      role: "assistant",
      agent: agent,
      content: "An older hosted response",
      created_at: started_at + 10.seconds
    )
    @chat.agent_runtime_interactions.create!(
      agent: agent,
      trigger_kind: "conversation",
      started_at: started_at,
      finished_at: started_at + 20.seconds,
      telemetry_schema_version: 1,
      usage_scope: "trigger",
      usage_complete: true,
      provider: "anthropic",
      model: "claude-sonnet-5",
      uncached_input_tokens: 1_000,
      cache_creation_input_tokens: 0,
      cache_read_input_tokens: 0,
      output_tokens: 25
    )

    get account_chat_messages_path(@account, @chat), as: :json

    response_message = response.parsed_body["messages"].find { |row| row["id"] == message.to_param }
    assert_equal "0.00225", response_message.dig("interaction_cost", "amount_usd")
  end

  test "a typed message is saved as its author's, with no recording" do
    assert_difference "Message.count" do
      post account_chat_messages_path(@account, @chat), params: {
        message: { content: "Hello AI" }
      }
    end

    message = Message.last
    assert_equal "Hello AI", message.content
    assert_equal "user", message.role
    assert_equal @user, message.user
    assert_equal @chat, message.chat
    assert_not message.audio_source
    assert_not message.audio_recording.attached?

    assert_redirected_to account_chat_path(@account, @chat)
  end

  test "an archived conversation takes no new messages, and says so" do
    @chat.update!(archived_at: Time.current)

    assert_no_difference "Message.count" do
      post account_chat_messages_path(@account, @chat), params: { message: { content: "Too late" } }, as: :json
    end
    assert_response :unprocessable_entity
    assert_match "archived", response.parsed_body["error"]
  end

  test "a failure after the send committed still reports it sent" do
    assert_difference "Message.count", 1 do
      ModerateMessageJob.stub(:perform_later, ->(*) { raise "moderation queue down" }) do
        post account_chat_messages_path(@account, @chat), params: { message: { content: "Committed" } }
      end
    end

    assert_redirected_to account_chat_path(@account, @chat)
    assert_nil flash[:alert]
  end

  test "a file with no caption is a message on the web too" do
    file = fixture_file_upload("test_image.png", "image/png")

    assert_difference "Message.count" do
      post account_chat_messages_path(@account, @chat), params: {
        message: { content: "" },
        files: [ file ]
      }
    end

    message = Message.last
    assert_equal "", message.content.to_s
    assert_equal [ "test_image.png" ], message.attachments.map { |f| f.filename.to_s }
  end

  test "should scope to current account" do
    # Create a completely separate user and account
    other_user = User.create!(
      email_address: "msgother@example.com"
    )
    other_user.profile.update!(first_name: "Other", last_name: "User")
    other_account = other_user.personal_account
    other_chat = other_account.chats.create!(
      model_id: "gpt-4o",
      title: "Other Account Chat"
    )

    # Should return 404 when trying to post to a chat in a different account
    post account_chat_messages_path(@account, other_chat), params: {
      message: { content: "Should fail" }
    }
    assert_response :not_found
  end

  test "should require authentication" do
    delete logout_path

    post account_chat_messages_path(@account, @chat), params: {
      message: { content: "Should fail" }
    }
    assert_response :redirect
  end

  test "should require content" do
    assert_no_difference "Message.count" do
      post account_chat_messages_path(@account, @chat), params: {
        message: { content: "" }
      }
      assert_response :redirect
    end
    assert_match "Content can't be blank", flash[:alert]
  end

  test "should require content for JSON requests" do
    assert_no_difference "Message.count" do
      post account_chat_messages_path(@account, @chat), params: {
        message: { content: "" }
      }, as: :json
      assert_response :unprocessable_entity
      assert_includes response.parsed_body["errors"], "Content can't be blank"
    end
  end

  # Edit Last Message feature tests

  test "can edit message even with subsequent messages" do
    message = @chat.messages.create!(user: @user, role: "user", content: "Original")
    @chat.messages.create!(role: "assistant", content: "Response")

    patch message_path(message), params: { message: { content: "Updated" } }

    assert_response :ok
    assert_equal "Updated", message.reload.content
  end

  test "an edit to nothing is refused with the reason and keeps the message" do
    message = @chat.messages.create!(user: @user, role: "user", content: "Original")

    assert_no_difference "AuditLog.count" do
      patch message_path(message), params: { message: { content: "" } }, as: :json
    end

    assert_response :unprocessable_entity
    assert_includes response.parsed_body["errors"], "Content can't be blank"
    assert_equal "Original", message.reload.content
  end

  test "cannot edit another user's message" do
    other_user = User.create!(email_address: "editother@example.com")
    other_user.profile.update!(first_name: "Other", last_name: "User")
    message = @chat.messages.create!(user: other_user, role: "user", content: "Their message")

    patch message_path(message), params: { message: { content: "Hacked" } }

    assert_response :forbidden
  end

  test "cannot edit assistant messages" do
    message = @chat.messages.create!(role: "assistant", content: "AI response")

    patch message_path(message), params: { message: { content: "Modified" } }

    assert_response :forbidden
  end

  test "update scopes to current account" do
    other_user = User.create!(email_address: "updateother@example.com")
    other_user.profile.update!(first_name: "Other", last_name: "User")
    other_account = other_user.personal_account
    other_chat = other_account.chats.create!(model_id: "gpt-4o")
    other_message = other_chat.messages.create!(user: other_user, role: "user", content: "Their message")

    patch message_path(other_message), params: { message: { content: "Hacked" } }

    assert_response :not_found
  end

  test "someone who has left an account can no longer change what they wrote there" do
    team = accounts(:team_account)
    message = team.chats.create!(model_id: "openrouter/auto").messages.create!(user: @user, role: "user", content: "Written as a member")
    team.memberships.find_by!(user: @user).update_columns(confirmed_at: nil)

    patch message_path(message), params: { message: { content: "Changed since" } }
    assert_response :not_found
    delete message_path(message), as: :json
    assert_response :not_found
    assert_equal [ "Written as a member", false ], [ message.reload.content, message.discarded? ]
  end

  test "update requires authentication" do
    message = @chat.messages.create!(user: @user, role: "user", content: "Original")

    delete logout_path

    patch message_path(message), params: { message: { content: "Updated" } }
    assert_response :redirect
  end

  # Delete Message feature tests

  test "deleting an already-deleted message is a no-op" do
    message = @chat.messages.create!(user: @user, role: "user", content: "Twice")
    delete message_path(message), as: :json
    revision = message.reload.revision

    # Still a no-op when the whole conversation has been deleted since.
    @chat.discard!
    assert_no_difference "AuditLog.count" do
      delete message_path(message), as: :json
    end

    assert_response :ok
    assert_equal revision, message.reload.revision
  end

  test "a deleted message cannot be edited" do
    message = @chat.messages.create!(user: @user, role: "user", content: "Gone")
    message.discard!

    patch message_path(message), params: { message: { content: "Back" } }, as: :json

    assert_response :not_found
    assert_equal "Gone", message.reload.content
  end

  test "can delete message even with subsequent messages" do
    message = @chat.messages.create!(user: @user, role: "user", content: "Original")
    @chat.messages.create!(role: "assistant", content: "Response")

    assert_no_difference "Message.count" do
      assert_difference "Message.kept.count", -1 do
        delete message_path(message), as: :json
      end
    end

    assert_response :ok
    assert message.reload.discarded?
    assert_equal "Original", message.content
  end

  test "cannot delete another user's message" do
    other_user = User.create!(email_address: "deleteother@example.com")
    other_user.profile.update!(first_name: "Other", last_name: "User")
    message = @chat.messages.create!(user: other_user, role: "user", content: "Their message")

    assert_no_difference "Message.kept.count" do
      delete message_path(message), as: :json
    end

    assert_response :forbidden
  end

  test "cannot delete assistant messages" do
    message = @chat.messages.create!(role: "assistant", content: "AI response")

    assert_no_difference "Message.kept.count" do
      delete message_path(message), as: :json
    end

    assert_response :forbidden
  end

  test "destroy scopes to current account" do
    other_user = User.create!(email_address: "destroyother@example.com")
    other_user.profile.update!(first_name: "Other", last_name: "User")
    other_account = other_user.personal_account
    other_chat = other_account.chats.create!(model_id: "gpt-4o")
    other_message = other_chat.messages.create!(user: other_user, role: "user", content: "Their message")

    assert_no_difference "Message.kept.count" do
      delete message_path(other_message), as: :json
    end

    assert_response :not_found
  end

  test "destroy requires authentication" do
    message = @chat.messages.create!(user: @user, role: "user", content: "Original")

    delete logout_path

    delete message_path(message), as: :json
    assert_response :redirect
  end

  # Audit logging tests

  test "update creates audit log" do
    message = @chat.messages.create!(user: @user, role: "user", content: "Original")

    assert_difference "AuditLog.count", 1 do
      patch message_path(message), params: { message: { content: "Updated content" } }
    end

    assert_response :ok
    audit = AuditLog.last
    assert_equal "update_message", audit.action
    assert_equal message, audit.auditable
    assert_equal @user, audit.user
    assert_equal "Original", audit.data["old_content"]
    assert_equal "Updated content", audit.data["new_content"]
  end

  test "destroy creates audit log" do
    message = @chat.messages.create!(user: @user, role: "user", content: "To be deleted")

    assert_difference "AuditLog.count", 1 do
      delete message_path(message), as: :json
    end

    assert_response :ok
    audit = AuditLog.last
    assert_equal "delete_message", audit.action
    assert_equal @user, audit.user
    assert_equal "To be deleted", audit.data["content"]
  end

  # Site admin tests

  test "site admin can edit another user's message" do
    # Create message from regular user
    other_user = User.create!(email_address: "admintestreg@example.com")
    other_user.profile.update!(first_name: "Regular", last_name: "User")
    message = @chat.messages.create!(user: other_user, role: "user", content: "Regular user message")

    # Log out and log in as site admin
    delete logout_path
    admin_user = users(:site_admin_user)
    post login_path, params: { email_address: admin_user.email_address, password: "password123" }

    patch message_path(message), params: { message: { content: "Admin edited" } }

    assert_response :ok
    assert_equal "Admin edited", message.reload.content
  end

  test "site admin can delete another user's message" do
    # Create message from regular user
    other_user = User.create!(email_address: "admintestreg2@example.com")
    other_user.profile.update!(first_name: "Regular", last_name: "User")
    message = @chat.messages.create!(user: other_user, role: "user", content: "To be admin deleted")

    # Log out and log in as site admin
    delete logout_path
    admin_user = users(:site_admin_user)
    post login_path, params: { email_address: admin_user.email_address, password: "password123" }

    assert_difference "Message.kept.count", -1 do
      delete message_path(message), as: :json
    end

    assert_response :ok
  end

  # Auto-trigger mentioned agents tests

  test "a web human mention dispatches only the lowest-ID namesake" do
    first = @account.agents.create!(name: "Namesake", system_prompt: "Test", runtime: "external")
    second = @account.agents.create!(name: "namesake", system_prompt: "Test", runtime: "external")
    chat = @account.chats.create!(manual_responses: true, agents: [ second, first ])

    assert_enqueued_jobs 1, only: MessageDispatchJob do
      post account_chat_messages_path(@account, chat), params: { message: { content: "@NAMESAKE hello" } }
    end
    assert_equal [ first.id ], chat.messages.last.message_dispatch.target_agent_ids
  end

  # Audio recording attachment tests

  test "creates message with audio_recording when audio_signed_id present" do
    blob = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new("fake audio data"),
      filename: "recording.webm",
      content_type: "audio/webm"
    )

    assert_difference "Message.count" do
      post account_chat_messages_path(@account, @chat), params: {
        message: { content: "Voice message" },
        audio_signed_id: blob.signed_id
      }
    end

    message = Message.last
    assert message.audio_recording.attached?
    assert_equal "recording.webm", message.audio_recording.filename.to_s
    assert message.audio_source
  end

  # Voice mode (VoiceMode): a spoken turn is flagged only when the account
  # may use the mode, and refused (nothing written) when it may not.

  test "a voice mode send without a recording (the rough fallback) is still flagged and spoken" do
    Setting.instance.update!(voice_mode_scope: "account_choice")
    @account.update!(voice_mode_enabled: true, openai_api_key: "sk-account")

    post account_chat_messages_path(@account, @chat), params: {
      message: { content: "What is on today?" }, voice_mode: "true"
    }, as: :json
    assert_response :created

    message = Message.last
    assert message.voice_mode?
    assert message.audio_source?
    assert_not message.audio_recording.attached?
    assert_equal true, JSON.parse(@response.body).fetch("voice_mode")
  end

  # #797: a held turn is retried with the identity of its first send. If that
  # first POST committed and only its response was lost, and a resident has
  # replied since, the repeat-of-the-last-message guard no longer sees it.
  test "a voice turn retried with its submission identity gets its first message back, even after a reply" do
    Setting.instance.update!(voice_mode_scope: "account_choice")
    @account.update!(voice_mode_enabled: true, openai_api_key: "sk-account")
    send_turn = ->(extra = {}) {
      post account_chat_messages_path(@account, @chat), params: {
        message: { content: "Five, six, seven, eight." }, voice_mode: "true"
      }.merge(extra), as: :json
    }

    send_turn.call(client_message_id: "turn-abc12345")
    assert_response :created
    first = Message.last
    @chat.messages.create!(role: "assistant", content: "Heard you.", suppress_automatic_dispatch: true)

    assert_no_difference "Message.count" do
      send_turn.call(client_message_id: "turn-abc12345")
    end
    assert_response :ok
    body = JSON.parse(@response.body)
    assert_equal true, body["duplicate"]
    assert_equal first.to_param, body["id"].to_s

    # Negative control: without the identity the same retry posts twice.
    assert_difference "Message.count", 1 do
      send_turn.call
    end
    assert_response :created
  end

  test "a send that loses the race to its twin gets the twin's message back" do
    send_turn = -> {
      post account_chat_messages_path(@account, @chat),
        params: { message: { content: "Said once." }, client_message_id: "turn-race1234" }, as: :json
    }
    send_turn.call
    first = Message.last
    @chat.messages.create!(role: "assistant", content: "Heard you.", suppress_automatic_dispatch: true)

    # The twin commits after this request has looked for it: its first look finds nothing.
    looks = 0
    controller = MessagesController.new
    controller.define_singleton_method(:find_submission) { |id| (looks += 1) == 1 ? nil : super(id) }
    MessagesController.stub :new, controller do
      assert_no_difference("Message.count") { send_turn.call }
    end

    assert_response :ok
    assert_equal [ true, first.to_param ], response.parsed_body.values_at("duplicate", "id")
  end

  # #770: since #761 the panel sends every clean turn with its recording, the
  # way a voice note goes; refusing it lost every clean turn.
  test "a voice mode send that carries its recording is created with the recording attached" do
    Setting.instance.update!(voice_mode_scope: "account_choice")
    @account.update!(voice_mode_enabled: true, openai_api_key: "sk-account")
    blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("fake audio data"), filename: "turn.wav", content_type: "audio/wav")

    assert_difference [ "Message.count", "ActiveStorage::Attachment.count" ], 1 do
      post account_chat_messages_path(@account, @chat), params: {
        message: { content: "What is on today?" }, audio_signed_id: blob.signed_id, voice_mode: "true"
      }, as: :json
    end
    assert_response :created

    message = Message.last
    assert_equal "What is on today?", message.content
    assert message.voice_mode?
    assert message.audio_source?
    assert message.audio_recording.attached?
    assert_equal blob.id, message.audio_recording.blob.id
    assert_equal true, JSON.parse(@response.body).fetch("voice_mode")
  end

  test "a voice mode send is refused when the account may not use the mode, and the refusal says why" do
    Setting.instance.update!(voice_mode_scope: "account_choice")
    @account.update!(voice_mode_enabled: false, openai_api_key: "sk-account")

    assert_no_difference "Message.count" do
      post account_chat_messages_path(@account, @chat), params: { message: { content: "Hello" }, voice_mode: "1" }, as: :json
    end
    assert_response :forbidden
    assert_equal "account_disabled", JSON.parse(@response.body).dig("voice_mode", "reason")

    @account.update!(voice_mode_enabled: true, openai_api_key: nil, use_system_ai_credentials: false)
    assert_no_difference "Message.count" do
      post account_chat_messages_path(@account, @chat), params: { message: { content: "Hello" }, voice_mode: "1" }, as: :json
    end
    assert_response :forbidden
    assert_equal "no_transcription_key", JSON.parse(@response.body).dig("voice_mode", "reason")
  end

  test "a submission identity in the wrong shape is ignored, not stored" do
    post account_chat_messages_path(@account, @chat), params: { message: { content: "Typed." }, client_message_id: "no spaces allowed" }, as: :json
    assert_response :created
    assert_nil Message.last.client_message_id
  end

  test "an ordinary send is not a voice mode turn, whatever the account's switch" do
    Setting.instance.update!(voice_mode_scope: "enabled")
    post account_chat_messages_path(@account, @chat), params: { message: { content: "Typed." } }, as: :json
    assert_response :created
    assert_not Message.last.voice_mode?
  end

  # #94 B, step 4b-ii: acceptance (message, audit, wake intent) is one
  # transaction; the wake is enqueued after it commits.
  test "a failed wake enqueue after acceptance is still a created send, left pending for the sweeper" do
    chat = mention_chat
    MessageDispatchJob.stub(:perform_later, ->(*) { raise "synthetic enqueue failure" }) do
      post account_chat_messages_path(@account, chat), params: { message: { content: "Hello @Grok" } }, as: :json
    end

    assert_response :created
    message = chat.messages.last
    assert AuditLog.where(action: "create_message", auditable: message).exists?
    assert_equal "pending", message.message_dispatch.status
  end

  test "a failing create audit saves and wakes nothing" do
    chat = mention_chat
    dispatched = false
    assert_no_difference [ "Message.count", "MessageDispatch.count" ] do
      AuditLog.stub(:create!, ->(**) { raise "synthetic audit failure" }) do
        MessageDispatchJob.stub(:perform_later, ->(*) { dispatched = true }) do
          post account_chat_messages_path(@account, chat), params: { message: { content: "Hello @Grok" } }, as: :json
        end
      end
    end

    assert_response :unprocessable_entity
    assert response.parsed_body["errors"].first.present?
    assert_not dispatched
  end

  test "a mention while live activity is off is refused truthfully and saves nothing" do
    chat = mention_chat
    with_live_activity_off do
      assert_no_difference [ "Message.count", "MessageDispatch.count", "AuditLog.count" ] do
        post account_chat_messages_path(@account, chat), params: { message: { content: "Hello @Grok" } }, as: :json
      end
      assert_response :service_unavailable
      assert_match "not sent", response.parsed_body["errors"].first

      assert_difference "Message.count" do
        post account_chat_messages_path(@account, chat), params: { message: { content: "No mention" } }, as: :json
      end
      assert_response :created
    end
  end

  private

  def with_live_activity_off
    previous = ENV["SOULSHOUSE_LIVE_ACTIVITY"]
    ENV["SOULSHOUSE_LIVE_ACTIVITY"] = "0"
    yield
  ensure
    ENV["SOULSHOUSE_LIVE_ACTIVITY"] = previous
  end

  def mention_chat
    agent = @account.agents.create!(name: "Grok", system_prompt: "Test", runtime: "external")
    # Two residents: with one, a human message wakes it automatically instead.
    bystander = @account.agents.create!(name: "Bystander", system_prompt: "Test", runtime: "external")
    chat = @account.chats.new(model_id: "openrouter/auto", manual_responses: true)
    chat.agent_ids = [ agent.id, bystander.id ]
    chat.save!
    chat
  end

end
