require "test_helper"

class Chats::DraftsControllerTest < ActionDispatch::IntegrationTest

  setup do
    Setting.instance.update!(allow_chats: true)
    @user = users(:user_1)
    @account = accounts(:team_account)
    @chat = @account.chats.create!(model_id: "openrouter/auto", title: "Draft test")
    post login_path, params: { email_address: @user.email_address, password: "password123" }
    @path = account_chat_draft_path(@account, @chat)
  end

  test "private empty draft, autosave and fresh client read" do
    get @path, as: :json
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal({ "content" => "", "revision" => 0 }, response.parsed_body["draft"])

    assert_no_difference [ "Message.count", "AuditLog.count", "AgentRuntimeInteraction.count" ] do
      patch @path, params: { content: "Careful\ncomments", revision: 0 }, as: :json
    end
    assert_response :success
    assert_equal 1, response.parsed_body.dig("draft", "revision")
    other = open_session
    other.post login_path, params: { email_address: @user.email_address, password: "password123" }
    other.get @path, as: :json
    assert_equal "Careful\ncomments", other.response.parsed_body.dig("draft", "content")
  end

  test "stale or absent revisions cannot overwrite or resurrect a cleared draft" do
    patch @path, params: { content: "first", revision: 0 }, as: :json
    patch @path, params: { content: "", revision: 1 }, as: :json
    assert_response :success
    [ 0, 1, nil, "garbage", "2junk" ].each do |revision|
      patch @path, params: { content: "stale", revision: revision }, as: :json
      assert_response :conflict
      assert_equal({ "content" => "", "revision" => 2 }, response.parsed_body["draft"])
    end
  end

  test "missing null structured and oversized text do not erase a draft" do
    patch @path, params: { content: "keep", revision: 0 }, as: :json
    [ nil, { bad: "text" }, [ "text" ], "x" * 100_001 ].each do |content|
      patch @path, params: { content: content, revision: 1 }, as: :json
      assert_response :unprocessable_entity
    end
    assert_equal "keep", ConversationDraft.last.content
  end

  test "other account denied and another member sees only their own draft" do
    patch @path, params: { content: "private", revision: 0 }, as: :json
    other = users(:existing_user)
    assert @account.memberships.find_by!(user: other).confirmed?
    post login_path, params: { email_address: other.email_address, password: "password123" }
    get @path, params: { user_id: @user.id }, as: :json
    assert_response :success
    assert_equal "", response.parsed_body.dig("draft", "content")
    @account.memberships.find_by!(user: other).destroy!
    get @path, as: :json
    assert_response :not_found
    assert_equal "private", ConversationDraft.find_by!(user: @user).content
  end

  test "successful send consumes matching draft atomically and rejects late saves" do
    patch @path, params: { content: "send me", revision: 0 }, as: :json
    assert_difference "Message.count", 1 do
      post account_chat_messages_path(@account, @chat),
        params: { message: { content: "send me" }, draft_revision: 1 }, as: :json
    end
    assert_response :created
    assert_equal({ "content" => "", "revision" => 2 }, response.parsed_body["draft"])
    patch @path, params: { content: "late autosave", revision: 1 }, as: :json
    assert_response :conflict
  end

  test "multipart line endings do not conflict with the saved multiline draft" do
    content = "  First line\n\nSecond line  \n"
    patch @path, params: { content: content, revision: 0 }, as: :json

    assert_difference "Message.count", 1 do
      post account_chat_messages_path(@account, @chat),
        params: { message: { content: content.gsub("\n", "\r\n") }, draft_revision: 1 },
        headers: { "Accept" => "application/json" }
    end

    assert_response :created
    assert_equal content, @chat.messages.last.content
    assert_equal({ "content" => "", "revision" => 2 }, response.parsed_body["draft"])
  end

  test "line ending tolerance does not accept stale revisions or changed whitespace" do
    content = "First line\nSecond line "
    patch @path, params: { content: content, revision: 0 }, as: :json

    [ [ content.gsub("\n", "\r\n"), 0 ], [ content.strip, 1 ] ].each do |text, revision|
      assert_no_difference "Message.count" do
        post account_chat_messages_path(@account, @chat),
          params: { message: { content: text }, draft_revision: revision }, as: :json
      end
      assert_response :conflict
      assert_equal content, ConversationDraft.find_by!(chat: @chat, user: @user).content
    end
  end

  test "a tab belonging to a previous login cannot save or send as the replacement user" do
    headers = { "X-Draft-User" => users(:existing_user).to_param }
    patch @path, params: { content: "previous user's text", revision: 0 }, headers: headers, as: :json
    assert_response :forbidden
    assert_no_difference "Message.count" do
      post account_chat_messages_path(@account, @chat),
        params: { message: { content: "previous user's text" }, draft_revision: 0 }, headers: headers, as: :json
    end
    assert_response :forbidden
    assert_equal 0, ConversationDraft.count
  end

  test "site admin browsing does not widen private draft access" do
    admin = users(:site_admin_user)
    post login_path, params: { email_address: admin.email_address, password: "password123" }
    get @path, as: :json
    assert_response :not_found
    assert_equal 0, ConversationDraft.count
  end

  test "disabled accounts and unconfirmed membership cannot retrieve drafts" do
    patch @path, params: { content: "private", revision: 0 }, as: :json
    @account.update!(disabled_at: Time.current)
    get @path, as: :json
    assert_response :not_found
    @account.update!(disabled_at: nil)
    @account.memberships.find_by!(user: @user).update!(confirmed_at: nil)
    get @path, as: :json
    assert_response :not_found
    assert_equal "private", ConversationDraft.last.content
  end

  test "failed and conflicting sends retain draft and do not post" do
    patch @path, params: { content: "keep", revision: 0 }, as: :json
    assert_no_difference "Message.count" do
      post account_chat_messages_path(@account, @chat),
        params: { message: { content: "keep" }, draft_revision: 0 }, as: :json
    end
    assert_response :conflict
    assert_equal "keep", ConversationDraft.last.content
    assert_no_difference "Message.count" do
      post account_chat_messages_path(@account, @chat),
        params: { message: { content: "different" }, draft_revision: 1 }, as: :json
    end
    assert_response :conflict
    patch @path, params: { content: "", revision: 1 }, as: :json
    post account_chat_messages_path(@account, @chat),
      params: { message: { content: "" }, draft_revision: 2 }, as: :json
    assert_response :unprocessable_entity
    assert_equal 2, ConversationDraft.last.revision
  end

  test "retrying own last message consumes the draft and returns the existing message" do
    existing = @chat.messages.create!(user: @user, role: "user", content: "Already landed")
    patch @path, params: { content: "Already landed", revision: 0 }, as: :json
    assert_response :ok

    assert_no_difference "Message.count" do
      post account_chat_messages_path(@account, @chat),
        params: { message: { content: "Already landed" }, draft_revision: 1 }, as: :json
    end

    assert_response :ok
    body = response.parsed_body
    assert_equal true, body["duplicate"]
    assert_equal existing.to_param, body["id"]
    assert_equal({ "content" => "", "revision" => 2 }, body["draft"])
    draft = ConversationDraft.find_by!(chat: @chat, user: @user)
    assert_equal "", draft.content
    assert_equal 2, draft.revision
  end

  test "duplicate of another author's last message keeps the draft unconsumed" do
    other_user = users(:existing_user)
    @chat.messages.create!(user: other_user, role: "user", content: "Same text")
    patch @path, params: { content: "Same text", revision: 0 }, as: :json
    assert_response :ok

    assert_no_difference "Message.count" do
      post account_chat_messages_path(@account, @chat),
        params: { message: { content: "Same text" }, draft_revision: 1 }, as: :json
    end

    assert_response :ok
    body = response.parsed_body
    assert_equal true, body["duplicate"]
    assert_nil body["draft"]
    draft = ConversationDraft.find_by!(chat: @chat, user: @user)
    assert_equal "Same text", draft.content
    assert_equal 1, draft.revision
  end

  test "retrying own last message with a stale draft revision still conflicts" do
    @chat.messages.create!(user: @user, role: "user", content: "Already landed")
    patch @path, params: { content: "Already landed", revision: 0 }, as: :json

    assert_no_difference "Message.count" do
      post account_chat_messages_path(@account, @chat),
        params: { message: { content: "Already landed" }, draft_revision: 0 }, as: :json
    end

    assert_response :conflict
    draft = ConversationDraft.find_by!(chat: @chat, user: @user)
    assert_equal "Already landed", draft.content
    assert_equal 1, draft.revision
  end

  test "retrying the same voice recording consumes the draft and returns the existing message" do
    recording = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new("recording-one"), filename: "recording.webm", content_type: "audio/webm"
    )
    existing = @chat.messages.create!(user: @user, role: "user", content: "Voice note transcript", audio_source: true)
    existing.audio_recording.attach(recording)
    patch @path, params: { content: "Voice note transcript", revision: 0 }, as: :json
    assert_response :ok

    assert_no_difference "Message.count" do
      post account_chat_messages_path(@account, @chat),
        params: { message: { content: "Voice note transcript" }, draft_revision: 1, audio_signed_id: recording.signed_id },
        as: :json
    end

    assert_response :ok
    body = response.parsed_body
    assert_equal true, body["duplicate"]
    assert_equal existing.to_param, body["id"]
    assert_equal({ "content" => "", "revision" => 2 }, body["draft"])
    draft = ConversationDraft.find_by!(chat: @chat, user: @user)
    assert_equal "", draft.content
    assert_equal 2, draft.revision
  end

  test "a different voice recording with the same transcript keeps the draft unconsumed" do
    first_recording = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new("recording-one"), filename: "first.webm", content_type: "audio/webm"
    )
    second_recording = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new("recording-two"), filename: "second.webm", content_type: "audio/webm"
    )
    existing = @chat.messages.create!(user: @user, role: "user", content: "Same transcript", audio_source: true)
    existing.audio_recording.attach(first_recording)
    patch @path, params: { content: "Same transcript", revision: 0 }, as: :json
    assert_response :ok

    assert_no_difference "Message.count" do
      post account_chat_messages_path(@account, @chat),
        params: { message: { content: "Same transcript" }, draft_revision: 1, audio_signed_id: second_recording.signed_id },
        as: :json
    end

    assert_response :ok
    body = response.parsed_body
    assert_equal true, body["duplicate"]
    assert_nil body["draft"]
    draft = ConversationDraft.find_by!(chat: @chat, user: @user)
    assert_equal "Same transcript", draft.content
    assert_equal 1, draft.revision
  end

  test "a voice recording matching a prior text-only message or invalid audio_signed_id keeps the draft unconsumed" do
    recording = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new("recording-new"), filename: "new.webm", content_type: "audio/webm"
    )
    @chat.messages.create!(user: @user, role: "user", content: "Text first")
    patch @path, params: { content: "Text first", revision: 0 }, as: :json
    assert_response :ok

    [ recording.signed_id, "invalid-signed-id" ].each do |signed_id|
      assert_no_difference "Message.count" do
        post account_chat_messages_path(@account, @chat),
          params: { message: { content: "Text first" }, draft_revision: 1, audio_signed_id: signed_id },
          as: :json
      end

      assert_response :ok
      body = response.parsed_body
      assert_equal true, body["duplicate"]
      assert_nil body["draft"]
      draft = ConversationDraft.find_by!(chat: @chat, user: @user)
      assert_equal "Text first", draft.content
      assert_equal 1, draft.revision
    end
  end

end
