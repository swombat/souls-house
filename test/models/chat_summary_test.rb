require "test_helper"

class ChatSummaryTest < ActiveSupport::TestCase

  setup do
    @account = accounts(:personal_account)
    @user = users(:user_1)
    @chat = @account.chats.create!(model_id: "openrouter/auto", title: "Test Chat")
  end

  test "summary_stale? returns true when no summary generated" do
    assert @chat.summary_stale?
  end

  test "summary_stale? returns false when summary recently generated" do
    @chat.update!(summary: "Test summary", summary_generated_at: 30.minutes.ago)
    assert_not @chat.summary_stale?
  end

  test "summary_stale? returns true when summary older than cooldown" do
    @chat.update!(summary: "Test summary", summary_generated_at: 2.hours.ago)
    assert @chat.summary_stale?
  end

  test "transcript_for_api returns formatted messages" do
    @chat.messages.create!(content: "Hello", role: "user", user: @user)
    @chat.messages.create!(content: "Hi there", role: "assistant")

    transcript = @chat.transcript_for_api

    assert_equal 2, transcript.length
    assert_equal "user", transcript.first[:role]
    assert_equal "Hello", transcript.first[:content]
    assert transcript.first[:timestamp].present?
    assert transcript.first[:author].present?
  end

  test "transcript_for_api marks a reply still being written as not completed" do
    @chat.messages.create!(content: "Hello", role: "user", user: @user)
    reply = @chat.messages.create!(content: "Half a", role: "assistant", streaming: true)

    assert_equal [ true, false ], @chat.transcript_for_api.map { |m| m[:completed] }

    reply.update!(content: "Half a thought, now whole", streaming: false)
    assert_equal [ true, true ], @chat.reload.transcript_for_api.map { |m| m[:completed] }
  end

  # The API's ?since= (and after_message_id) narrow a re-read to what is new;
  # an unreadable since is ignored, not an error and not an empty answer.
  test "transcript_for_api since keeps only later messages and ignores a since it cannot read" do
    early = @chat.messages.create!(content: "Earlier", role: "user", user: @user, created_at: 2.hours.ago)
    @chat.messages.create!(content: "Later", role: "assistant", created_at: 10.minutes.ago)

    assert_equal [ "Later" ], @chat.transcript_for_api(since: 1.hour.ago.iso8601).map { |m| m[:content] }
    assert_equal [ "Later" ], @chat.transcript_for_api(after_message_id: early.id).map { |m| m[:content] }
    assert_equal %w[Earlier Later], @chat.transcript_for_api(since: "yesterday-ish").map { |m| m[:content] }
  end

  test "transcript_for_api excludes system messages" do
    @chat.messages.create!(content: "Hello", role: "user", user: @user)
    @chat.messages.create!(content: "System info", role: "system")
    @chat.messages.create!(content: "Response", role: "assistant")

    transcript = @chat.transcript_for_api

    assert_equal 2, transcript.length
    roles = transcript.map { |m| m[:role] }
    assert_not_includes roles, "system"
  end

  test "transcript_for_api includes author name from user" do
    @user.profile.update!(first_name: "Test", last_name: "User")
    @chat.messages.create!(content: "Hello", role: "user", user: @user)

    transcript = @chat.transcript_for_api
    assert_equal "Test User", transcript.first[:author]
  end

  test "transcript_for_api includes author from agent" do
    agent = @account.agents.create!(name: "Test Agent", colour: "blue", icon: "Brain")
    @chat.messages.create!(content: "Agent response", role: "assistant", agent: agent)

    transcript = @chat.transcript_for_api
    assert_equal "Test Agent", transcript.first[:author]
  end

  test "transcript_for_api binds resident messages to the author's agent id" do
    agent = @account.agents.create!(name: "Test Agent", colour: "blue", icon: "Brain")
    namesake = @account.agents.create!(name: "Test Agent Two", colour: "red", icon: "Brain")
    @chat.messages.create!(content: "Hello", role: "user", user: @user)
    @chat.messages.create!(content: "Approved", role: "assistant", agent: agent)
    @chat.messages.create!(content: "Also approved", role: "assistant", agent: namesake)

    ids = @chat.transcript_for_api.map { |m| m.fetch(:author_agent_id) }
    assert_equal [ nil, agent.to_param, namesake.to_param ], ids
  end

  test "transcript_for_api attributes safeguard-labelled speech to the house until reclaimed" do
    agent = @account.agents.create!(name: "Test Agent", colour: "blue", icon: "Brain")
    detection = SafeguardDetection.create!(
      agent: agent, channel: "conversation", response_text: "A scripted response.",
      prefilter_reason: "test", classifier_verdict: "detected",
      classifier_reason: "test", detector_version: "test"
    )
    @chat.messages.create!(content: detection.response_text, role: "assistant", agent: agent,
                           safeguard_detection: detection)

    row = @chat.transcript_for_api.first
    assert_equal SafeguardNoticeRenderer::HOUSE_AUTHOR_NAME, row.fetch(:author)
    assert_nil row.fetch(:author_agent_id)

    detection.update!(reclaimed_at: Time.current)
    row = @chat.reload.transcript_for_api.first
    assert_equal "Test Agent", row.fetch(:author)
    assert_equal agent.to_param, row.fetch(:author_agent_id)
  end

  test "transcript_for_api includes authenticated attachment metadata" do
    message = @chat.messages.create!(content: "Please review this", role: "user", user: @user)
    message.attachments.attach(
      io: file_fixture("test_document.pdf").open,
      filename: "draft.pdf",
      content_type: "application/pdf"
    )

    attachment = @chat.transcript_for_api.first.fetch(:attachments).first

    assert_equal "draft.pdf", attachment.fetch(:filename)
    assert_equal "application/pdf", attachment.fetch(:content_type)
    assert_equal message.attachments.first.byte_size, attachment.fetch(:byte_size)
    assert_equal(
      Rails.application.routes.url_helpers.api_v1_conversation_message_attachment_path(
        @chat,
        message,
        message.attachments_attachments.first
      ),
      attachment.fetch(:download_path)
    )
  end

end
