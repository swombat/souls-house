require "test_helper"

class ChatsControllerTest < ActionDispatch::IntegrationTest

  setup do
    @user = users(:user_1)
    @account = accounts(:personal_account)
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

  test "should get index" do
    get account_chats_path(@account)
    assert_response :success
  end

  test "new conversation props mark hosted residents invited by default and guests according to their membership" do
    nexus = accounts(:team_account)
    local = agents(:other_account_agent)
    guest = agents(:research_assistant)
    membership = nexus.guest_memberships.create!(agent: guest, added_by: @user)

    get new_account_chat_path(nexus)
    assert_response :success
    by_id = inertia_props.dig("props", "agents").index_by { |row| row["id"] }
    assert_equal({ "guest" => false, "invite" => true }, { "guest" => by_id.dig(local.to_param, "guest"), "invite" => by_id.dig(local.to_param, "invite_to_new_conversations") })
    assert_equal({ "guest" => true, "invite" => false }, { "guest" => by_id.dig(guest.to_param, "guest"), "invite" => by_id.dig(guest.to_param, "invite_to_new_conversations") })

    membership.update!(invite_to_new_conversations: true)
    @inertia_props = nil
    get new_account_chat_path(nexus)
    by_id = inertia_props.dig("props", "agents").index_by { |row| row["id"] }
    assert_equal true, by_id.dig(guest.to_param, "invite_to_new_conversations")
  end

  test "the chat pages carry the account's voice mode status" do
    Setting.instance.update!(voice_mode_scope: "account_choice")
    @account.update!(voice_mode_enabled: true, use_system_ai_credentials: false, openai_api_key: nil)

    get account_chat_path(@account, @chat)
    assert_equal({ "offered" => true, "available" => false, "reason" => "no_transcription_key", "speech_engine" => "phonon" },
      inertia_props.dig("props", "voice_mode"))

    @account.update!(openai_api_key: "sk-account")
    @inertia_props = nil
    get account_chats_path(@account)
    assert_equal({ "offered" => true, "available" => true, "reason" => nil, "speech_engine" => "phonon" }, inertia_props.dig("props", "voice_mode"))

    Setting.instance.update!(voice_mode_scope: "disabled")
    @inertia_props = nil
    get new_account_chat_path(@account)
    assert_equal "site_disabled", inertia_props.dig("props", "voice_mode", "reason")
  end

  test "sidebar leaves out quiet rhythm runs and brings them back once a person replies" do
    resident = agents(:research_assistant)
    rhythm = Rhythm.create!(account: @account, creator_agent: resident, title: "House watch", opening: "Look round.",
      agents: [ resident ], cadence: "daily", time_of_day: "09:00", timezone: "UTC", next_run_at: 1.hour.ago)
    run = rhythm.fire!(now: Time.current).occurrence.chat

    get account_chats_path(@account)
    assert_not_includes inertia_shared_props.fetch("chats").pluck("id"), run.to_param
    get account_chat_path(@account, run)
    assert_response :success, "a quiet run still opens as an ordinary conversation"

    run.messages.create!(role: "user", user: @user, content: "Seen it.", suppress_automatic_dispatch: true)
    @inertia_props = nil # the helper memoizes the first response's props
    get account_chats_path(@account)
    assert_includes inertia_shared_props.fetch("chats").pluck("id"), run.to_param
  end

  test "sidebar puts pinned conversations first, newest comment first, then the rest, then archived" do
    pin = @account.visual_tags.create!(**VisualTag::PIN, pinned: true)
    building = @account.visual_tags.create!(label: "Building", icon: "Wrench", colour: "blue")
    @chat.update!(last_message_at: 1.minute.ago)
    old_pin = @account.chats.create!(title: "Old pin", visual_tag: pin, last_message_at: 3.days.ago)
    new_pin = @account.chats.create!(title: "New pin", visual_tag: pin, last_message_at: 1.day.ago)
    tagged = @account.chats.create!(title: "Tagged", visual_tag: building, last_message_at: 2.minutes.ago)
    archived_pin = @account.chats.create!(title: "Archived pin", visual_tag: pin, last_message_at: 1.second.ago)
    archived_pin.archive!

    get account_chats_path(@account, show_archived: true)
    ids = inertia_shared_props.fetch("chats").pluck("id")
    expected = [ new_pin, old_pin, @chat, tagged, archived_pin ].map(&:to_param)
    assert_equal expected, ids & expected
  end

  test "sidebar leaves out conversations whose tag hides them, until shown, filtered to, or untagged" do
    done = @account.visual_tags.create!(label: "Done", icon: "Checks", colour: "green", hides_from_list: true)
    work = @account.visual_tags.create!(label: "Work", icon: "Wrench", colour: "blue")
    hidden = @account.chats.create!(title: "Finished", visual_tag: done)
    working = @account.chats.create!(title: "Working", visual_tag: work)
    other_room = @account.rooms.create!(name: "Elsewhere")
    elsewhere = @account.chats.create!(title: "Done elsewhere", visual_tag: done, room: other_room)
    sidebar_ids = lambda do |**params|
      @inertia_props = nil
      get account_chats_path(@account, **params)
      inertia_shared_props.fetch("chats").pluck("id")
    end

    ids = sidebar_ids.call
    assert_not_includes ids, hidden.to_param
    assert_includes ids, working.to_param
    assert_includes ids, @chat.to_param
    assert_equal [ hidden.to_param ], inertia_shared_props.fetch("hidden_chat_ids")
    assert_not hidden.reload.archived?

    assert_includes sidebar_ids.call(show_hidden: "true"), hidden.to_param
    assert_equal [ hidden.to_param ], sidebar_ids.call(tag: done.to_param)
    assert_equal [ working.to_param ], sidebar_ids.call(tag: work.to_param)
    assert_includes sidebar_ids.call(tag: "nonsense"), working.to_param

    hidden.update!(visual_tag: work)
    assert_includes sidebar_ids.call, hidden.to_param
    assert_empty inertia_shared_props.fetch("hidden_chat_ids")

    # All chats (a room choice that sticks) hides the same way and counts
    # hidden conversations from every room.
    assert_not_includes sidebar_ids.call(room: "all"), elsewhere.to_param
    assert_equal [ elsewhere.to_param ], inertia_shared_props.fetch("hidden_chat_ids")
  end

  test "renaming a conversation keeps the sidebar filter it was opened under" do
    done = @account.visual_tags.create!(label: "Done", icon: "Checks", colour: "green", hides_from_list: true)
    hidden = @account.chats.create!(title: "Finished", visual_tag: done)

    referer = account_chat_url(@account, hidden, show_hidden: true, tag: done.to_param, room: "all")
    patch account_chat_path(@account, hidden), params: { chat: { title: "Renamed" } },
      headers: { "Referer" => referer }
    target = URI.parse(response.location)
    assert_equal account_chat_path(@account, hidden), target.path
    assert_equal({ "room" => "all", "show_hidden" => "true", "tag" => done.to_param },
      Rack::Utils.parse_query(target.query))

    @inertia_props = nil
    get response.location
    assert_includes inertia_shared_props.fetch("chats").pluck("id"), hidden.to_param

    # Only allowlisted parameters, in their expected shapes, travel.
    patch account_chat_path(@account, hidden), params: { chat: { title: "Again" } },
      headers: { "Referer" => "http://www.example.com/x?show_hidden=yes&tag=1;drop&evil=1&show_archived=true" }
    assert_equal({ "show_archived" => "true" }, Rack::Utils.parse_query(URI.parse(response.location).query))

    # A bare edit still returns to the bare conversation.
    patch account_chat_path(@account, hidden), params: { chat: { title: "Bare" } }
    assert_nil URI.parse(response.location).query
  end

  test "sidebar includes legacy-prefixed threads for members and site admins by default" do
    resident_chat = @account.chats.create!(title: "[AGENT-ONLY] Old resident thread")
    archived_chat = @account.chats.create!(title: "[AGENT-ONLY] Archived", archived_at: Time.current)
    deleted_chat = @account.chats.create!(title: "[AGENT-ONLY] Deleted", discarded_at: Time.current)
    other_chat = accounts(:team_account).chats.create!(title: "[AGENT-ONLY] Other account")

    [ false, true ].each do |site_admin|
      @user.update!(is_site_admin: site_admin)
      [ account_chats_path(@account), new_account_chat_path(@account), account_chat_path(@account, @chat) ].each do |path|
        @inertia_props = nil
        get path
        assert_response :success
        ids = inertia_shared_props.fetch("chats").pluck("id")
        assert_includes ids, resident_chat.to_param
        assert_not_includes ids, archived_chat.to_param
        assert_not_includes ids, deleted_chat.to_param
        assert_not_includes ids, other_chat.to_param
      end
    end
  end

  test "should get new" do
    get new_account_chat_path(@account)
    assert_response :success
  end

  test "new chat excludes agents whose hosted runtime is still being prepared" do
    provisioning_agent = agents(:research_assistant)
    provisioning_agent.update!(
      runtime: "provisioning",
      birth_committed_at: Time.current
    )

    get new_account_chat_path(@account)

    assert_response :success
    agent_ids = inertia_shared_props.fetch("agents").pluck("id")
    assert_not_includes agent_ids, provisioning_agent.to_param
    assert_includes agent_ids, agents(:code_reviewer).to_param
  end

  test "new chat exposes OAuth subscription metadata and the chat usage setting" do
    agent = agents(:research_assistant)
    agent.update!(
      model_id: "x-ai/grok-4.6",
      runtime: "external",
      health_state: "healthy",
      provider_auth_modes: { "xai" => "oauth_account" },
      provider_connections: { "xai" => { "status" => "connected" } }
    )
    Setting.instance.update!(show_usage_in_chat: true)

    get new_account_chat_path(@account)

    agent_json = inertia_shared_props.fetch("agents").find { |item| item.fetch("id") == agent.to_param }
    assert_equal "xai", agent_json.dig("provider_subscription", "provider")
    assert_equal true, inertia_shared_props.fetch("show_usage_in_chat")
  end

  test "index redirects to agent creation when no active agents exist" do
    @account.agents.update_all(active: false)

    get account_chats_path(@account)

    assert_redirected_to account_agents_path(@account, create: true)
    assert_equal "Create a resident before starting a conversation", flash[:alert]
  end

  test "new redirects to agent creation when no active agents exist" do
    @account.agents.update_all(active: false)

    get new_account_chat_path(@account)

    assert_redirected_to account_agents_path(@account, create: true)
    assert_equal "Create a resident before starting a conversation", flash[:alert]
  end

  test "should show chat" do
    get account_chat_path(@account, @chat)
    assert_response :success
  end

  test "activity reads require chat access and never expose raw diagnostics" do
    @chat.agent_runtime_interactions.create!(
      agent: agents(:research_assistant), trigger_kind: "conversation",
      started_at: Time.current, stdout: "PRIVATE-CANARY", stderr: "PRIVATE-CANARY"
    )
    path = "/accounts/#{@account.to_param}/chats/#{@chat.to_param}/activity"
    get path, as: :json
    assert_response :success
    assert_equal 1, response.parsed_body["runtime_interactions"].length
    assert_not_includes response.body, "PRIVATE-CANARY"
    delete logout_path
    get path, as: :json
    assert_response :redirect
    assert_not_includes response.body, "PRIVATE-CANARY"
  end

  test "the timeline defers a finished run's events until its card asks for them" do
    agent = agents(:research_assistant)
    finished = @chat.agent_runtime_interactions.create!(
      agent: agent, trigger_kind: "conversation", run_id: SecureRandom.uuid,
      started_at: 2.minutes.ago, finished_at: 1.minute.ago, execution_state: "completed"
    )
    running = @chat.agent_runtime_interactions.create!(
      agent: agent, trigger_kind: "conversation", run_id: SecureRandom.uuid,
      started_at: 1.minute.ago, execution_state: "running"
    )
    [ finished, running ].each do |interaction|
      attempt = interaction.agent_runtime_attempts.create!(
        attempt_id: SecureRandom.uuid, number: 1, last_report_at: Time.current, snapshot: {}
      )
      105.times do |i|
        attempt.agent_runtime_events.create!(
          seq: i + 1, event_type: "commentary.completed", data: { "text" => "step #{i + 1}" }, payload_digest: "d#{i}"
        )
      end
    end
    path = "/accounts/#{@account.to_param}/chats/#{@chat.to_param}/activity"

    get path, as: :json
    rows = response.parsed_body["runtime_interactions"].index_by { |row| row["id"] }
    assert rows[finished.to_param]["events_deferred"]
    assert_nil rows[finished.to_param]["events"]
    assert_equal 100, rows[running.to_param]["events"].size
    assert_nil rows[running.to_param]["events_deferred"]

    get account_chat_path(@account, @chat)
    page_row = inertia_shared_props.fetch("runtime_interactions").find { |row| row["id"] == finished.to_param }
    assert page_row["events_deferred"]

    get path, params: { interaction: finished.to_param }, as: :json
    events = response.parsed_body.dig("runtime_interaction", "events")
    assert_equal 100, events.size
    assert_equal "step 6", events.first.dig("data", "text"), "keeps the latest 100, oldest first"
    assert_equal "step 105", events.last.dig("data", "text")

    other_chat = @account.chats.create!(title: "Elsewhere", manual_responses: true, agents: [ agent ])
    get "/accounts/#{@account.to_param}/chats/#{other_chat.to_param}/activity",
      params: { interaction: finished.to_param }, as: :json
    assert_response :not_found
  end

  test "old unfinished legacy runs do not bypass the bounded history slice" do
    agent = agents(:research_assistant)
    old = @chat.agent_runtime_interactions.create!(
      agent: agent, trigger_kind: "conversation", started_at: 2.days.ago, created_at: 2.days.ago
    )
    20.times do
      @chat.agent_runtime_interactions.create!(
        agent: agent, trigger_kind: "conversation", started_at: 1.hour.ago, finished_at: Time.current
      )
    end
    get "/accounts/#{@account.to_param}/chats/#{@chat.to_param}/activity", as: :json
    assert_response :success
    rows = response.parsed_body["runtime_interactions"]
    assert_equal 20, rows.size
    assert_not_includes rows.pluck("id"), old.to_param
  end

  test "group chat agent props use the safe list projection" do
    agent = agents(:research_assistant)
    agent.update!(
      telegram_bot_token: "telegram-token",
      trigger_bearer_token: "trigger-token"
    )
    group_chat = @account.chats.create!(
      title: "Safe agent props",
      manual_responses: true,
      agents: [ agent ]
    )

    get account_chat_path(@account, group_chat)

    agent_json = inertia_shared_props.fetch("agents").sole
    assert_equal(
      [ "active", "avatar_url", "can_remove_from_chat", "colour", "deprecated", "guest", "health_state", "icon", "id", "inference_setup_message", "invite_to_new_conversations", "model_id", "model_label", "model_selection", "name", "paused", "runtime", "unavailability_reason" ],
      agent_json.keys.sort
    )
    assert_equal(
      [ "choices", "default_label", "default_model_id", "label", "model_id", "paid", "problem", "reasoning_effort", "seat_model_id", "selected_by_conversation" ],
      agent_json.fetch("model_selection").keys.sort
    )
    assert_equal agent.to_param, agent_json.fetch("id")
  end

  test "show leaves the cost breakdown out of the first paint and sends it when the drawer asks" do
    @chat.messages.create!(
      role: "assistant",
      content: "Measured response",
      model_id_string: "openai/gpt-5.4",
      input_tokens: 100,
      cache_creation_tokens: 20,
      cached_tokens: 30,
      output_tokens: 40,
      thinking_tokens: 10
    )

    get account_chat_path(@account, @chat)
    assert_not inertia_shared_props.key?("cost_breakdown")

    get account_chat_path(@account, @chat), headers: {
      "X-Inertia" => "true", "X-Inertia-Version" => ViteRuby.digest,
      "X-Inertia-Partial-Component" => "chats/show", "X-Inertia-Partial-Data" => "cost_breakdown"
    }
    breakdown = inertia_shared_props["cost_breakdown"]
    assert_equal 1, breakdown["row_count"]
    assert_equal "openai/gpt-5.4", breakdown.dig("models", 0, "model")
    assert_equal 30, breakdown.dig("totals", "cache_read_input_tokens")
  end

  test "show omits per-message RubyLLM telemetry for non-site-admins" do
    @chat.messages.create!(
      role: "assistant",
      content: "Measured response",
      model_id_string: "openai/gpt-5.4",
      input_tokens: 100,
      cache_creation_tokens: 20,
      cached_tokens: 30,
      output_tokens: 40
    )

    get account_chat_path(@account, @chat)

    message = inertia_shared_props["messages"].find { |row| row["role"] == "assistant" }
    refute message.key?("ruby_llm_telemetry")
  end

  test "show includes per-message RubyLLM telemetry for site admins" do
    @chat.messages.create!(
      role: "assistant",
      content: "Measured response",
      model_id_string: "openai/gpt-5.4",
      input_tokens: 100,
      cache_creation_tokens: 20,
      cached_tokens: 30,
      output_tokens: 40
    )
    delete logout_path
    post login_path, params: {
      email_address: users(:site_admin_user).email_address,
      password: "password123"
    }

    get account_chat_path(@account, @chat)

    message = inertia_shared_props["messages"].find { |row| row["role"] == "assistant" }
    assert_equal(
      {
        "model" => "openai/gpt-5.4",
        "instrumentation_complete" => true,
        "input_tokens" => 100,
        "output_tokens" => 40,
        "cache_read_tokens" => 30,
        "cache_write_tokens" => 20
      },
      message["ruby_llm_telemetry"]
    )
  end

  test "show includes estimated interaction cost on an unambiguously linked hosted response" do
    agent = agents(:research_assistant)
    started_at = 1.minute.ago
    message = @chat.messages.create!(
      role: "assistant",
      agent: agent,
      content: "Hosted response",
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

    get account_chat_path(@account, @chat)

    response_message = inertia_shared_props["messages"].find { |row| row["id"] == message.to_param }
    assert_equal "0.00225", response_message.dig("interaction_cost", "amount_usd")
  end

  test "show omits interaction cost when one interaction posted several messages" do
    agent = agents(:research_assistant)
    started_at = 1.minute.ago
    messages = [
      @chat.messages.create!(role: "assistant", agent: agent, content: "First", created_at: started_at + 10.seconds),
      @chat.messages.create!(role: "assistant", agent: agent, content: "Second", created_at: started_at + 15.seconds)
    ]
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

    get account_chat_path(@account, @chat)

    response_messages = inertia_shared_props["messages"].select { |row| row["id"].in?(messages.map(&:to_param)) }
    assert response_messages.none? { |row| row.key?("interaction_cost") }
  end

  test "show includes estimated interaction cost for a wake with one obvious chat response" do
    agent = agents(:research_assistant)
    started_at = 1.minute.ago
    message = @chat.messages.create!(
      role: "assistant",
      agent: agent,
      content: "A wake response",
      created_at: started_at + 10.seconds
    )
    AgentRuntimeInteraction.create!(
      agent: agent,
      chat: nil,
      trigger_kind: "wake",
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

    get account_chat_path(@account, @chat)

    response_message = inertia_shared_props["messages"].find { |row| row["id"] == message.to_param }
    assert_equal "0.00225", response_message.dig("interaction_cost", "amount_usd")
  end

  test "should create chat with agents" do
    agent = agents(:research_assistant)

    assert_difference "Chat.count" do
      post account_chats_path(@account), params: { agent_ids: [ agent.to_param ] }
    end

    chat = Chat.last
    assert_equal "openrouter/auto", chat.model_id
    assert_equal @account, chat.account
    assert chat.manual_responses?
    assert_equal [ agent ], chat.agents
    assert_redirected_to account_chat_path(@account, chat)
  end

  test "update cannot turn a resident conversation into a bare-model chat" do
    chat = @account.chats.create!(title: "Resident room", manual_responses: true, agents: [ agents(:research_assistant) ])

    patch account_chat_path(@account, chat), params: { chat: { manual_responses: false, title: "Renamed" } }

    assert_redirected_to account_chat_path(@account, chat)
    assert chat.reload.group_chat?
    assert_equal "Renamed", chat.title
    assert_equal [ agents(:research_assistant).id ], chat.agent_ids
  end

  test "create rejects empty and malformed resident selections despite an explicit model" do
    [ [], [ "" ], [ [ agents(:research_assistant).to_param ] ], { id: agents(:research_assistant).to_param } ].each do |ids|
      assert_no_difference [ "Chat.count", "Message.count" ] do
        post account_chats_path(@account),
          params: { agent_ids: ids, chat: { model_id: "openai/gpt-4o", manual_responses: false }, message: "Must not persist" },
          as: :json
      end

      assert_redirected_to new_account_chat_path(@account)
      assert flash[:alert].present?
    end
  end

  test "acknowledges a first-message draft only after creating its conversation" do
    nonce = SecureRandom.uuid
    assert_difference "Chat.count", 1 do
      post account_chats_path(@account), params: {
        message: "Keep this first message", agent_ids: [ agents(:research_assistant).to_param ],
        draft_submission_id: nonce
      }, headers: { "X-Draft-User" => @user.to_param }
    end
    assert_equal nonce, flash[:draft_submission_id]
    follow_redirect!
    assert_equal nonce, inertia_shared_props.fetch("flash")["draft_submission_id"]
  end

  test "refused first-message draft has no success receipt" do
    [ [], [ agents(:other_account_agent).to_param ] ].each do |ids|
      assert_no_difference "Chat.count" do
        post account_chats_path(@account), params: {
          message: "Keep this refused message", agent_ids: ids, draft_submission_id: SecureRandom.uuid
        }
      end
      assert_redirected_to new_account_chat_path(@account)
      assert_nil flash[:draft_submission_id]
      follow_redirect!
    end
  end

  test "stale first-message tab cannot submit as a replacement user" do
    assert_no_difference "Chat.count" do
      post account_chats_path(@account), params: {
        message: "Private draft", agent_ids: [ agents(:research_assistant).to_param ],
        draft_submission_id: SecureRandom.uuid
      }, headers: { "X-Draft-User" => "previous-user" }
    end
    assert_response :forbidden
    assert_nil flash[:draft_submission_id]
  end

  test "oversized draft receipt is not stored in the session" do
    post account_chats_path(@account), params: {
      agent_ids: [ agents(:research_assistant).to_param ], draft_submission_id: "x" * 5000
    }
    assert_redirected_to account_chat_path(@account, Chat.last)
    assert_nil flash[:draft_submission_id]
  end

  test "preserves a title chosen before creation without generating another" do
    assert_no_enqueued_jobs only: GenerateTitleJob do
      post account_chats_path(@account), params: {
        chat: { title: "Paulina's conversation" },
        message: "First message",
        agent_ids: [ agents(:research_assistant).to_param ]
      }
    end
    assert_equal "Paulina's conversation", Chat.last.title
    assert_redirected_to account_chat_path(@account, Chat.last)
  end

  test "creates first voice message with its original recording" do
    blob = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new("synthetic audio"), filename: "recording.webm", content_type: "audio/webm"
    )
    post account_chats_path(@account), params: {
      agent_ids: [ agents(:research_assistant).to_param ],
      message: "My first voice note", audio_signed_id: blob.signed_id
    }
    message = Chat.last.messages.last
    assert_equal "My first voice note", message.content
    assert message.audio_source?
    assert_equal blob, message.audio_recording.blob
  end

  test "invalid initial audio signature does not lose the transcript" do
    post account_chats_path(@account), params: {
      agent_ids: [ agents(:research_assistant).to_param ],
      message: "Keep this transcript", audio_signed_id: "invalid"
    }
    message = Chat.last.messages.last
    assert_equal "Keep this transcript", message.content
    assert_not message.audio_source?
    assert_not message.audio_recording.attached?
  end

  test "should ignore model chat attributes when creating a chat" do
    agent = agents(:research_assistant)

    post account_chats_path(@account), params: {
      chat: {
        model_id: "gpt-4o",
        web_access: true,
        manual_responses: false
      },
      agent_ids: [ agent.to_param ]
    }

    chat = Chat.last
    assert_equal "openrouter/auto", chat.model_id
    assert_not chat.web_access?
    assert chat.manual_responses?
  end

  test "should not create chat without agents" do
    assert_no_difference "Chat.count" do
      post account_chats_path(@account)
    end

    assert_redirected_to new_account_chat_path(@account)
    assert_equal "Select at least one resident", flash[:alert]
  end

  test "should not create chat with an agent from another account" do
    other_agent = agents(:other_account_agent)

    assert_no_difference "Chat.count" do
      post account_chats_path(@account), params: { agent_ids: [ other_agent.to_param ] }
    end

    assert_redirected_to new_account_chat_path(@account)
    assert_equal "Select valid residents from this account", flash[:alert]
  end

  test "legacy DELETE cannot destroy a chat, its messages or their attached blob" do
    message = @chat.messages.create!(role: "user", user: @user, content: "Keep this message")
    message.attachments.attach(
      io: file_fixture("test_image.png").open,
      filename: "test_image.png",
      content_type: "image/png"
    )
    blob = message.attachments.first.blob

    assert_no_difference [ "Chat.count", "Message.count", "ActiveStorage::Blob.count" ] do
      delete account_chat_path(@account, @chat)
    end

    assert_response :not_found
    assert Chat.exists?(@chat.id)
    assert Message.exists?(message.id)
    assert ActiveStorage::Blob.exists?(blob.id)
    assert message.reload.attachments.attached?
    assert_equal "Keep this message", message.content
    assert_equal blob.id, message.attachments.first.blob.id
    assert_equal "Test Conversation", @chat.reload.title
    assert_not @chat.reload.discarded?
  end

  test "should scope chats to current account" do
    # Create a completely separate user and account
    other_user = User.create!(email_address: "other@example.com")
    other_user.profile.update!(first_name: "Other", last_name: "User")
    other_account = other_user.personal_account
    other_chat = other_account.chats.create!(
      model_id: "gpt-4o",
      title: "Other Account Chat"
    )

    # Debug: Check if manual scoping works
    assert_raises(ActiveRecord::RecordNotFound) do
      @account.chats.find(other_chat.id)
    end

    # Now test the controller - should return 404 when chat doesn't belong to account
    get account_chat_path(@account, other_chat)
    assert_response :not_found
  end

  test "chats blocked when disabled" do
    Setting.instance.update!(allow_chats: false)
    sign_in @user

    get account_chats_path(@account)
    assert_redirected_to root_path
    assert_match(/disabled/, flash[:alert])
  end

  test "should require authentication" do
    delete logout_path

    get account_chats_path(@account)
    assert_response :redirect
  end

  test "should create agent chat with message without triggering plain AI response" do
    agent = agents(:research_assistant)

    assert_difference "Chat.count" do
      assert_difference "Message.count" do
        assert_no_enqueued_jobs only: AiResponseJob do
          post account_chats_path(@account), params: {
            message: "Hello agent",
            agent_ids: [ agent.to_param ]
          }
        end
      end
    end

    chat = Chat.last
    message = chat.messages.last
    assert_equal "Hello agent", message.content
    assert_equal "user", message.role
    assert_equal @user, message.user
    assert_equal [ agent ], chat.agents
    assert_redirected_to account_chat_path(@account, chat)
  end

  test "should create chat with file attachments" do
    agent = agents(:research_assistant)
    file = fixture_file_upload("test_image.png", "image/png")

    assert_difference "Chat.count" do
      assert_difference "Message.count" do
        assert_no_enqueued_jobs only: AiResponseJob do
          post account_chats_path(@account), params: {
            message: "Please analyze this image",
            files: [ file ],
            agent_ids: [ agent.to_param ]
          }
        end
      end
    end

    chat = Chat.last
    message = chat.messages.last
    assert_equal "Please analyze this image", message.content
    assert_equal "user", message.role
    assert_equal @user, message.user

    # Verify file attachment
    assert message.attachments.attached?
    assert_equal 1, message.attachments.count
    assert_equal "test_image.png", message.attachments.first.filename.to_s

    assert_redirected_to account_chat_path(@account, chat)
  end

  test "should create chat with only files and no message content" do
    agent = agents(:research_assistant)
    file = fixture_file_upload("test_image.png", "image/png")

    assert_difference "Chat.count" do
      assert_difference "Message.count" do
        assert_no_enqueued_jobs only: AiResponseJob do
          post account_chats_path(@account), params: {
            message: "", # Empty message content
            files: [ file ],
            agent_ids: [ agent.to_param ]
          }
        end
      end
    end

    chat = Chat.last
    message = chat.messages.last
    assert_equal "", message.content
    assert_equal "user", message.role
    assert_equal @user, message.user

    # Verify file attachment works even without content
    assert message.attachments.attached?
    assert_equal 1, message.attachments.count
    assert_equal "test_image.png", message.attachments.first.filename.to_s

    assert_redirected_to account_chat_path(@account, chat)
  end

  test "update changes web access and model, and can turn web access back off" do
    assert_not @chat.web_access
    assert_equal "openrouter/auto", @chat.model_id

    patch account_chat_path(@account, @chat), params: {
      chat: { model_id: "openai/gpt-4o-mini", web_access: true }
    }

    assert_redirected_to account_chat_path(@account, @chat)
    @chat.reload
    assert_equal "openai/gpt-4o-mini", @chat.model_id
    assert @chat.web_access

    patch account_chat_path(@account, @chat), params: { chat: { web_access: false } }

    assert_redirected_to account_chat_path(@account, @chat)
    assert_not @chat.reload.web_access
    assert_equal "openai/gpt-4o-mini", @chat.model_id
  end

  test "update should scope to current account" do
    # Create a chat in a different account
    other_user = User.create!(email_address: "updateother@example.com")
    other_user.profile.update!(first_name: "Other", last_name: "User")
    other_account = other_user.personal_account
    other_chat = other_account.chats.create!(
      model_id: "gpt-4o",
      title: "Other Account Chat"
    )

    # Should return 404 when trying to update chat from different account
    patch account_chat_path(@account, other_chat), params: {
      chat: { web_access: true }
    }
    assert_response :not_found

    # Verify the chat was not modified
    other_chat.reload
    assert_not other_chat.web_access
  end

  test "update should require authentication" do
    delete logout_path

    patch account_chat_path(@account, @chat), params: {
      chat: { web_access: true }
    }
    assert_response :redirect

    # Verify the chat was not modified
    @chat.reload
    assert_not @chat.web_access
  end

  # Index ordering tests

  test "index lists active chats before archived ones, even when the archived one is newer" do
    archived_chat = @account.chats.create!(title: "Archived Chat", last_message_at: 1.minute.ago)
    archived_chat.archive!
    active_chat = @account.chats.create!(title: "Active Chat", last_message_at: 1.hour.ago)

    get account_chats_path(@account, show_archived: true)
    ids = inertia_shared_props.fetch("chats").pluck("id")

    assert_includes ids, active_chat.to_param
    assert_includes ids, archived_chat.to_param
    assert_operator ids.index(active_chat.to_param), :<, ids.index(archived_chat.to_param)
  end

  test "index leaves discarded chats out of the sidebar by default" do
    discarded_chat = @account.chats.create!(title: "Discarded Chat")
    discarded_chat.discard!

    get account_chats_path(@account)
    ids = inertia_shared_props.fetch("chats").pluck("id")

    assert_includes ids, @chat.to_param
    assert_not_includes ids, discarded_chat.to_param
  end

  test "archived sidebar filter applies on index new and show without widening account access" do
    archived_chat = @account.chats.create!(title: "Archived", archived_at: Time.current)
    deleted_chat = @account.chats.create!(title: "Deleted archive", archived_at: Time.current, discarded_at: Time.current)
    foreign_chat = accounts(:team_account).chats.create!(title: "Foreign archive", archived_at: Time.current)

    [ account_chats_path(@account), new_account_chat_path(@account), account_chat_path(@account, @chat) ].each do |path|
      [ nil, "false", "true" ].each do |show_archived|
        @inertia_props = nil
        get path, params: { show_archived: show_archived }
        assert_response :success
        ids = inertia_shared_props.fetch("chats").pluck("id")
        assert_includes ids, @chat.to_param
        assert_equal show_archived == "true", ids.include?(archived_chat.to_param)
        assert_not_includes ids, deleted_chat.to_param
        assert_not_includes ids, foreign_chat.to_param
      end
    end
  end

  test "confirmed ordinary member can include archived chats within the selected room" do
    account = accounts(:team_account)
    room = account.rooms.create!(name: "Study")
    active_chat = account.chats.create!(title: "Active", room: room)
    archived_chat = account.chats.create!(title: "Archived", room: room, archived_at: Time.current)
    main_archive = account.chats.create!(title: "Main archive", archived_at: Time.current)
    delete logout_path
    sign_in users(:existing_user)

    get account_chats_path(account, room: room.to_param, show_archived: true)
    assert_response :success
    ids = inertia_shared_props.fetch("chats").pluck("id")
    assert_includes ids, active_chat.to_param
    assert_includes ids, archived_chat.to_param
    assert_not_includes ids, main_archive.to_param
  end

  test "archived transcripts stay directly accessible with the archived filter off" do
    @chat.archive!

    get account_chat_path(@account, @chat)
    assert_response :success
    assert_equal @chat.to_param, inertia_shared_props.fetch("chat").fetch("id")
    assert_not_includes inertia_shared_props.fetch("chats").pluck("id"), @chat.to_param
  end

  test "show_deleted preserves its audit listing regardless of the archived filter" do
    archived_chat = @account.chats.create!(title: "Archived", archived_at: Time.current)
    deleted_chat = @account.chats.create!(title: "Deleted archive", archived_at: Time.current, discarded_at: Time.current)

    [ nil, "false", "true" ].each do |show_archived|
      @inertia_props = nil
      get account_chats_path(@account), params: { show_deleted: true, show_archived: show_archived }
      assert_response :success
      ids = inertia_shared_props.fetch("chats").pluck("id")
      assert_includes ids, archived_chat.to_param
      assert_includes ids, deleted_chat.to_param
    end
  end

  test "index includes discarded chats when the owner asks for show_deleted" do
    discarded_chat = @account.chats.create!(title: "Discarded Chat")
    discarded_chat.discard!

    get account_chats_path(@account, show_deleted: true)

    assert_includes inertia_shared_props.fetch("chats").pluck("id"), discarded_chat.to_param
  end

  test "show_deleted works for confirmed members, not just owners" do
    team_account = accounts(:team_account)
    member_user = users(:existing_user) # confirmed member (role: member) via the team_member membership
    discarded_chat = team_account.chats.create!(title: "Discarded Chat")
    discarded_chat.discard!

    delete logout_path
    post login_path, params: { email_address: member_user.email_address, password: "password123" }

    get account_chats_path(team_account, show_deleted: true)

    assert_includes inertia_shared_props.fetch("chats").pluck("id"), discarded_chat.to_param
  end

  # Pagination tests (now via messages#index)

  test "messages index returns JSON with pagination info" do
    chat = @account.chats.create!(model_id: "openrouter/auto")
    messages = 50.times.map { |i| chat.messages.create!(content: "Message #{i}", role: "user", user: @user) }

    get account_chat_messages_path(@account, chat, before_id: messages.last.to_param),
        headers: { "Accept" => "application/json" }

    assert_response :success
    json = JSON.parse(response.body)
    assert json.key?("oldest_id")
    assert_equal 30, json["messages"].length  # Default limit is 30
    assert_equal true, json["has_more"], "19 older messages remain beyond the page"
  end

  test "messages index returns messages before specified ID" do
    chat = @account.chats.create!(model_id: "openrouter/auto")
    messages = 10.times.map { |i| chat.messages.create!(content: "Message #{i}", role: "user", user: @user) }
    middle = messages[5]

    get account_chat_messages_path(@account, chat, before_id: middle.to_param),
        headers: { "Accept" => "application/json" }

    assert_response :success
    json = JSON.parse(response.body)

    # All returned messages should have IDs less than the middle message
    returned_ids = json["messages"].map { |m| Message.decode_id(m["id"]) }
    assert returned_ids.all? { |id| id < middle.id }
  end

  test "messages index includes per-message RubyLLM telemetry for site admins" do
    chat = @account.chats.create!(model_id: "openrouter/auto")
    assistant_message = chat.messages.create!(
      role: "assistant",
      content: "Older measured response",
      model_id_string: "anthropic/claude-opus-4-6",
      input_tokens: 200,
      output_tokens: 50,
      cached_tokens: 150,
      cache_creation_tokens: 25
    )
    newer_message = chat.messages.create!(role: "user", content: "Newer message", user: @user)
    delete logout_path
    post login_path, params: {
      email_address: users(:site_admin_user).email_address,
      password: "password123"
    }

    get account_chat_messages_path(@account, chat, before_id: newer_message.to_param),
        headers: { "Accept" => "application/json" }

    assert_response :success
    json = JSON.parse(response.body)
    message = json["messages"].find { |row| row["id"] == assistant_message.to_param }
    assert_equal 150, message.dig("ruby_llm_telemetry", "cache_read_tokens")
    assert_equal 25, message.dig("ruby_llm_telemetry", "cache_write_tokens")
  end

  test "messages index returns empty when no more messages" do
    chat = @account.chats.create!(model_id: "openrouter/auto")
    message = chat.messages.create!(content: "Only message", role: "user", user: @user)

    get account_chat_messages_path(@account, chat, before_id: message.to_param),
        headers: { "Accept" => "application/json" }

    assert_response :success
    json = JSON.parse(response.body)
    assert_equal [], json["messages"]
    assert_equal false, json["has_more"]
  end

  test "messages index requires authentication" do
    delete logout_path

    chat = @account.chats.create!(model_id: "openrouter/auto")
    message = chat.messages.create!(content: "Test", role: "user")

    get account_chat_messages_path(@account, chat, before_id: message.to_param),
        headers: { "Accept" => "application/json" }

    assert_response :redirect
  end

  test "messages index scopes to current account" do
    other_user = User.create!(email_address: "paginationother@example.com")
    other_user.profile.update!(first_name: "Other", last_name: "User")
    other_account = other_user.personal_account
    other_chat = other_account.chats.create!(model_id: "openrouter/auto")
    message = other_chat.messages.create!(content: "Test", role: "user", user: other_user)

    get account_chat_messages_path(@account, other_chat, before_id: message.to_param),
        headers: { "Accept" => "application/json" }

    assert_response :not_found
  end

  test "messages index indicates has_more false when no more messages" do
    chat = @account.chats.create!(model_id: "openrouter/auto")
    # Create 5 messages (0-4)
    messages = 5.times.map { |i| chat.messages.create!(content: "Message #{i}", role: "user", user: @user) }

    # Request messages before the last one (message 4)
    # Should get messages 0-3 (4 messages), and there should be no more
    get account_chat_messages_path(@account, chat, before_id: messages.last.to_param),
        headers: { "Accept" => "application/json" }

    assert_response :success
    json = JSON.parse(response.body)
    assert_equal false, json["has_more"], "Should indicate no more messages"
  end

  # Search tests

  test "search finds matching messages case-insensitively and skips the rest" do
    match = @chat.messages.create!(content: "Ruby on Rails is great", role: "user", user: @user)
    @chat.messages.create!(content: "The AI responds with helpful information", role: "assistant")

    get search_account_chats_path(@account), params: { q: "ruby ON rails" }

    assert_response :success
    results = inertia_shared_props.fetch("results")
    assert_equal [ match.to_param ], results.pluck("id")
    assert_equal @chat.to_param, results.sole.fetch("chat_id")
    assert_includes results.sole.fetch("snippet"), "Ruby on Rails"
  end

  test "search paginates matching messages newest first within the current account" do
    # Search has a fixed limit of 20, so 41 matches exercise a partial third page.
    newest_at = 1.hour.ago
    messages = 41.times.map do |i|
      @chat.messages.create!(
        content: "Pagy regression match #{i}", role: "user", user: @user,
        created_at: newest_at - i.minutes, suppress_automatic_dispatch: true
      )
    end
    other_user = User.create!(email_address: "pagedsearchother@example.com")
    other_chat = other_user.personal_account.chats.create!(model_id: "openrouter/auto")
    other_chat.messages.create!(
      content: "Pagy regression match from another account", role: "user", user: other_user,
      created_at: newest_at + 1.minute, suppress_automatic_dispatch: true
    )

    [ [ 1, 0, 20, nil, 2 ], [ 2, 20, 20, 1, 3 ], [ 3, 40, 1, 2, nil ] ].each do |page, offset, size, previous_page, next_page|
      @inertia_props = nil # The helper memoizes props across requests.
      get search_account_chats_path(@account), params: { q: "Pagy regression match", page: page }

      assert_response :success
      props = inertia_shared_props
      assert_equal messages.slice(offset, size).map(&:to_param), props.fetch("results").pluck("id"),
        "Search page #{page} should contain only its ordered account-scoped matches"
      assert_equal({
        "count" => 41, "page" => page, "pages" => 3, "last" => 3,
        "from" => offset + 1, "to" => offset + size,
        "prev" => previous_page, "next" => next_page,
        "series" => [ "1", "2", "3" ], "per_page" => "20"
      }, props.fetch("pagination"))
    end
  end

  test "search with empty query returns no results" do
    @chat.messages.create!(content: "Anything at all", role: "user", user: @user)

    get search_account_chats_path(@account), params: { q: "   " }

    assert_response :success
    assert_equal [], inertia_shared_props.fetch("results")
  end

  test "search excludes discarded chats and other accounts" do
    @chat.messages.create!(content: "Find me in search", role: "user", user: @user)
    @chat.discard!
    other_user = User.create!(email_address: "searchother@example.com")
    other_user.profile.update!(first_name: "Other", last_name: "User")
    other_chat = other_user.personal_account.chats.create!(model_id: "openrouter/auto")
    other_chat.messages.create!(content: "Find me in search too", role: "user", user: other_user)

    get search_account_chats_path(@account), params: { q: "Find me" }

    assert_response :success
    assert_equal [], inertia_shared_props.fetch("results")
  end

  test "search without query param renders page" do
    get search_account_chats_path(@account)
    assert_response :success
    assert_equal({}, inertia_shared_props.fetch("errors"))
  end

  test "search requires authentication" do
    delete logout_path
    get search_account_chats_path(@account), params: { q: "test" }
    assert_response :redirect
  end

end
