require "test_helper"
require "webmock/minitest"

class ExternalAgentResponseRequestTest < ActiveSupport::TestCase

  test "a run refused while the container is paused says paused, cause unconfirmed; otherwise unreachable" do
    agent = agents(:research_assistant)
    agent.update!(runtime: "external", uuid: SecureRandom.uuid, endpoint_url: "https://agent.example.com",
      trigger_bearer_token: "synthetic", container_name: "resident-paused-dispatch-test",
      health_state: "unhealthy", consecutive_health_failures: 6)
    {
      paused: [ "container_paused", "#{agent.name}'s container is paused, and what paused it isn't confirmed" ],
      running: [ "unknown", "#{agent.name} is currently unreachable on its external runtime" ],
      unknown: [ "unknown", "#{agent.name} is currently unreachable on its external runtime" ]
    }.each do |state, (category, words)|
      chat = agent.account.chats.create!(title: "Paused #{state}", manual_responses: true, agents: [ agent ])
      run = AgentRuntimeInteraction.reserve!(agent: agent, chat: chat)
      Backup::ContainerPause.stub(:state, state) do
        ExternalAgentResponseRequest.new(agent: agent, chat: chat, interaction: run).send(:notify_unreachable)
      end
      assert_equal category, run.reload.failure_category, state.inspect
      assert_includes chat.messages.order(:id).last.content, words
    end
  end

  test "asynchronous conversation returns queued and mints callback credentials only on admission" do
    agent = agents(:research_assistant)
    agent.update!(runtime: "external", uuid: SecureRandom.uuid, endpoint_url: "https://agent.example.com",
      trigger_bearer_token: "synthetic", health_state: "healthy", consecutive_health_failures: 0)
    chat = agent.account.chats.create!(title: "Async probe", manual_responses: true, agents: [ agent ])
    sandbox = Object.new
    sandbox.define_singleton_method(:with_runtime) { |&block| block.call }
    ResidentTurn.stub(:enabled?, true) do
      Agents::Sandbox.stub(:new, sandbox) do
        assert_equal 202, ExternalAgentResponseRequest.new(agent: agent, chat: chat).call[:status]
      end
    end
    interaction = chat.agent_runtime_interactions.last
    assert_equal "queued", interaction.execution_state
    assert_nil interaction.activity_token_digest
    assert_nil interaction.finished_at
    ResidentTurn.admit!
    turn = interaction.resident_turn
    turn.prepare!
    token = JSON.parse(turn.payload).dig("activity", "token")
    assert interaction.reload.valid_activity_token?(token)
    turn.prepare!
    assert_equal token, JSON.parse(turn.reload.payload).dig("activity", "token")
    assert_not_requested :post, /agent\.example\.com/
  end

  test "startup and connection failures release their reservation during the request" do
    agent = agents(:research_assistant)
    agent.update!(runtime: "external", uuid: SecureRandom.uuid, endpoint_url: "https://agent.example.com",
      trigger_bearer_token: "synthetic", health_state: "healthy", consecutive_health_failures: 0)
    [ :startup, :connect, :network_unreachable ].each do |stage|
      chat = agent.account.chats.create!(title: "Failure probe", manual_responses: true, agents: [ agent ])
      sandbox = Object.new
      sandbox.define_singleton_method(:with_runtime) do |&block|
        raise "Synthetic Docker startup failure" if stage == :startup
        block.call
      end
      stub_request(:post, "https://agent.example.com/trigger").to_raise(Errno::ECONNREFUSED) if stage == :connect
      stub_request(:post, "https://agent.example.com/trigger").to_raise(Errno::ENETUNREACH) if stage == :network_unreachable
      Agents::Sandbox.stub(:new, sandbox) do
        assert_equal 0, ExternalAgentResponseRequest.new(agent: agent, chat: chat).call[:status]
      end
      run = chat.agent_runtime_interactions.last
      assert_equal "failed", run.execution_state
      assert run.finished_at?
      assert_not chat.agent_response_active?(agent)
    end
  end

  test "memory trigger automatically provisions and uses only bounded latest message" do
    agent = agents(:research_assistant)
    agent.update_columns(runtime: "external")
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Synthetic recall")
    chat.messages.create!(role: "user", content: "Current query " * 250)
    request = ExternalAgentResponseRequest.new(agent: agent, chat: chat)
    payload = request.send(:memory_trigger_payload)
    vault = agent.reload.memory_vault
    assert vault
    assert_equal 2_000, payload.dig(:memory, :query).length
    assert payload.dig(:memory, :query).start_with?("Current query")
    vault.update!(suspended_at: Time.current)
    assert_empty request.send(:memory_trigger_payload)
  end

  test "trigger request points external agent at the API skill file" do
    agent = agents(:research_assistant)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "External prompt")
    chat.messages.create!(role: "user", content: "Can you see this transcript?")
    request = ExternalAgentResponseRequest.new(agent: agent, chat: chat, wake_source_kinds: [ "human" ])
    text = request.send(:request_text)

    assert_includes text, "SOULSHOUSE_BEARER_TOKEN"
    assert_includes text, "soulshouse-post-message"
    assert_includes text, "/usr/local/share/helixkit-agent/soulshouse-api.md"
    assert_includes text, "Prefer piping the message through stdin"
    assert_includes text, "Do not put prose containing `$`, backticks"
    assert_includes text, "explicit human request"
    assert_includes text, "normally expecting a visible reply"
    assert_includes text, "final answer in this Chaos runtime is diagnostic stdout only"
    assert_includes text, "must post it to souls.house yourself before exiting"
    assert_includes text, "no separate confirmation is needed"
    assert_includes text, "default for this trigger is that you post a reply"
    assert_includes text, "choosing not to is also a valid response"
    assert_includes text, "already authorized"
    assert_includes text, "post your own messages"
    assert_includes text, "stdout is diagnostic only"
    assert_includes text, "explain your reason briefly on stdout"
    assert_includes text, "Conversation metadata"
    assert_includes text, "title: External prompt"
    refute_includes text, "agent_only:"
    assert_includes text, "LIVE SOULS.HOUSE TRANSCRIPT FROM DATABASE"
    assert_includes text, "message_count_included: 1"
    assert_includes text, "BEGIN LIVE SOULS.HOUSE TRANSCRIPT FROM DATABASE"
    assert_includes text, "END LIVE SOULS.HOUSE TRANSCRIPT FROM DATABASE"
    assert_includes text, "Only the LIVE SOULS.HOUSE TRANSCRIPT section above is the current stored conversation transcript"
    assert_includes text, "Can you see this transcript?"
    refute_includes text, "Cross-room attention"

    # Sovereignty guard: assistant-pattern nudges that previously crept in.
    # The agent's outputs are messages, not "assistant messages"; the trigger
    # is an invitation, not a "decide and act now" imperative; the transcript
    # is rendered with names, not role labels like "user (..." / "assistant (...".
    refute_includes text, "post your own assistant messages"
    refute_includes text, "Do not offer to post later"
    refute_includes text, "decide and act now"
    refute_includes text, "Do not ask for a second confirmation"
    refute_includes text, "asking you to act"
    # No live run, no run id for the helper: the optional quiet reason isn't offered.
    refute_includes text, "soulshouse-quiet-reason"
  end

  test "a live run is offered the optional, public quiet reason" do
    agent = agents(:research_assistant)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Quiet offer")
    chat.messages.create!(role: "user", content: "Anyone?")
    run = chat.agent_runtime_interactions.create!(agent: agent, trigger_kind: "conversation",
      started_at: Time.current, run_id: SecureRandom.uuid, execution_state: "queued")
    text = ExternalAgentResponseRequest.new(agent: agent, chat: chat, interaction: run).send(:request_text)

    assert_includes text, "soulshouse-quiet-reason #{chat.to_param}"
    assert_includes text, "It is public"
    assert_includes text, "not a verified explanation"
    assert_includes text, "wakes nobody"
    assert_includes text, "does not excuse work you have said you will do"
    assert_includes text, "nothing is taken from stdout"
    assert_includes text, "explain your reason briefly on stdout"
    # #864: the plan helper is not offered in the wake (Daniel, JqRkMY YVvlVw).
    refute_includes text, "soulshouse-plan"
  end

  test "request text includes the sub-agent policy section only when enabled" do
    agent = agents(:research_assistant)
    # Sub-agents come with the account's Colleagues plan.
    agent.account.assign_attributes(use_system_ai_credentials: false, granted_plan: "colleagues")
    Account::AI_PROVIDERS.each_key { |provider| agent.account.public_send("#{provider}_api_key=", nil) }
    agent.account.save!
    agent.account.openrouter_api_key = "sk-or-test"
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Sub-agent policy prompt")
    chat.messages.create!(role: "user", content: "Can you delegate part of this?")

    agent.update!(subagents_enabled: false)
    disabled_text = ExternalAgentResponseRequest.new(agent: agent, chat: chat).send(:request_text)
    refute_includes disabled_text, "Sub-agents: standing permission"

    agent.update!(subagents_enabled: true, subagent_models: [ "openrouter:deepseek/deepseek-v4-pro-0813" ])
    enabled_text = ExternalAgentResponseRequest.new(agent: agent, chat: chat).send(:request_text)
    assert_includes enabled_text, "Sub-agents: standing permission"
    assert_includes enabled_text, "standing permission to use sub-agents"
    assert_includes enabled_text, "DeepSeek V4 Pro 0813"
  end

  test "a resumed session's delta carries the revocation after sub-agents are switched off" do
    agent = agents(:research_assistant)
    agent.account.update!(use_system_ai_credentials: false, openrouter_api_key: "sk-or-test", granted_plan: "colleagues")
    agent.update!(persistent_session: true, subagents_enabled: true,
                  subagent_models: [ "openrouter:deepseek/deepseek-v4-pro-0813" ])
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Sub-agent revocation")
    first = chat.messages.create!(role: "user", content: "Please delegate this")
    AgentRuntimeInteraction.create!(
      agent: agent, chat: chat, trigger_kind: "conversation", session_id: "s",
      requested_by: "test", started_at: 1.minute.ago, last_included_message_id: first.id,
      chaos_session_id: "chaos-1", transport_status: 200, runtime_status: "ok"
    )
    chat.messages.create!(role: "user", content: "Actually, stop delegating")

    assert_includes ExternalAgentResponseRequest.new(agent: agent, chat: chat).send(:request_delta_text),
      "Sub-agents: standing permission"

    agent.update!(subagents_enabled: false)
    delta = ExternalAgentResponseRequest.new(agent: agent, chat: chat).send(:request_delta_text)

    assert_includes delta, "Sub-agents: no standing permission"
    refute_includes delta, "DeepSeek V4 Pro 0813"
  end

  test "fresh and resumed guidance depends on wake provenance not human recency or title" do
    agent = agents(:research_assistant)
    agent.update!(persistent_session: true)
    cases = {
      [] => "The source of this wake was not recorded",
      [ "unknown" ] => "The source of this wake was not recorded",
      [ "human" ] => "explicit human request",
      [ "peer" ] => "A fellow resident requested",
      [ "scheduled" ] => "A scheduled wake invited",
      [ "human", "peer" ] => "requests from both a human and a fellow resident",
      [ "scheduled", "human" ] => "explicit human request",
      [ "scheduled", "peer" ] => "A fellow resident requested",
      [ "human", "unknown" ] => "explicit human request"
    }
    [ false, true ].each do |recent|
      chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "[AGENT-ONLY] Quiet room")
      first = chat.messages.create!(role: "user", content: "An old request", created_at: 13.hours.ago,
        suppress_automatic_dispatch: true)
      AgentRuntimeInteraction.create!(agent: agent, chat: chat, trigger_kind: "conversation",
        started_at: 1.minute.ago, last_included_message_id: first.id,
        chaos_session_id: "source-matrix", transport_status: 200, runtime_status: "ok")
      chat.messages.create!(role: "user", content: "A current request",
        suppress_automatic_dispatch: true) if recent

      cases.each do |kinds, source_text|
        request = ExternalAgentResponseRequest.new(agent: agent, chat: chat, wake_source_kinds: kinds)
        [ :request_text, :request_delta_text ].each do |builder|
          text = request.send(builder)
          assert_includes text, source_text
          if kinds.include?("scheduled") && (kinds.include?("human") || kinds.include?("peer"))
            assert_includes text, "A scheduled task also contributed"
          end
          if kinds.include?("unknown") && kinds.include?("human")
            assert_includes text, "At least one coalesced request has no recorded source"
          end
          refute_includes text, "The user pressed the agent button"
          refute_includes text, "no-recent-human-message"
          refute_includes text, "agent_only:"
          if kinds.include?("human")
            assert_includes text, "This trigger is itself the user asking"
            assert_includes text, "default for this trigger is that you post a reply"
            assert_includes text, "choosing not to is also a valid response"
          else
            assert_includes text, "If the live transcript contains a direct human request for you"
            assert_includes text, "A visible reply may be useful but silence is often correct"
            assert_includes text, "Do not post merely to acknowledge wakefulness"
            refute_includes text, "default for this trigger is that you post a reply"
          end
        end
      end
    end
  end

  test "persisted source including legacy empty source wins over initializer hints" do
    agent = agents(:research_assistant)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Persisted source")
    interaction = AgentRuntimeInteraction.create!(agent: agent, chat: chat,
      trigger_kind: "conversation", started_at: Time.current, wake_source_kinds: [ "peer" ])
    request = ExternalAgentResponseRequest.new(agent: agent, chat: chat, interaction: interaction,
      wake_source_kinds: [ "human" ])
    assert_includes request.send(:request_text), "A fellow resident requested"
    interaction.update!(wake_source_kinds: [])
    assert_includes request.send(:request_text), "The source of this wake was not recorded"
    refute_includes request.send(:request_text), "This trigger is itself the user asking"
  end

  test "rhythm context does not override human peer or unknown wake provenance" do
    agent = agents(:research_assistant)
    agent.update!(persistent_session: true)
    rhythm = Rhythm.create!(account: agent.account, creator: users(:user_1), agents: [ agent ],
      title: "Returning", opening: "Saved invitation", cadence: "daily",
      time_of_day: "09:00", timezone: "UTC")
    occurrence = rhythm.fire!(manual: true, request_key: SecureRandom.uuid).occurrence
    AgentRuntimeInteraction.create!(agent: agent, chat: occurrence.chat, trigger_kind: "conversation",
      started_at: 1.minute.ago, last_included_message_id: occurrence.message.id,
      chaos_session_id: "rhythm-source", transport_status: 200, runtime_status: "ok")
    [ [ "human" ], [ "peer" ], [ "human", "peer" ], [ "scheduled", "human" ],
      [ "scheduled", "peer" ], [], [ "scheduled" ] ].each do |kinds|
      request = ExternalAgentResponseRequest.new(agent: agent, chat: occurrence.chat, wake_source_kinds: kinds)
      [ :request_text, :request_delta_text ].each do |builder|
        text = request.send(builder)
        assert_includes text, "RHYTHM INVITATION (platform provenance)"
        if kinds == [ "scheduled" ]
          assert_includes text, "A scheduled rhythm has opened"
          assert_includes text, "creator's standing invitation"
          assert_includes text, "Do not manufacture a finding to justify the rhythm"
        else
          refute_includes text, "A scheduled rhythm has opened"
          refute_includes text, "creator's standing invitation"
          refute_includes text, "Do not manufacture a finding to justify the rhythm"
          assert_includes text, "explicit human request" if kinds.include?("human") && !kinds.include?("peer")
          assert_includes text, "A fellow resident requested" if kinds.include?("peer") && !kinds.include?("human")
        end
      end
    end
    occurrence.chat.messages.create!(role: "user", user: users(:user_1), content: "Later human message",
      suppress_automatic_dispatch: true)
    request = ExternalAgentResponseRequest.new(agent: agent, chat: occurrence.chat, wake_source_kinds: [ "scheduled" ])
    [ :request_text, :request_delta_text ].each do |builder|
      assert_includes request.send(builder), "A scheduled wake invited"
      refute_includes request.send(builder), "This trigger is itself the user asking"
    end
    interaction = AgentRuntimeInteraction.create!(agent: agent, chat: occurrence.chat,
      trigger_kind: "conversation", started_at: Time.current,
      message_dispatch: occurrence.message.message_dispatch, wake_source_kinds: [ "scheduled" ])
    request = ExternalAgentResponseRequest.new(agent: agent, chat: occurrence.chat, interaction: interaction)
    [ :request_text, :request_delta_text ].each do |builder|
      assert_includes request.send(builder), "A scheduled rhythm has opened"
      assert_includes request.send(builder), "RHYTHM INVITATION (platform provenance)"
    end
  end

  test "follow through and stalled sweep guidance wins in both builders even with human source" do
    agent = agents(:research_assistant)
    agent.update!(persistent_session: true)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Continuation")
    message = chat.messages.create!(role: "user", content: "A human request", suppress_automatic_dispatch: true)
    original = AgentRuntimeInteraction.create!(agent: agent, chat: chat, trigger_kind: "conversation",
      started_at: 2.minutes.ago, finished_at: 1.minute.ago, last_included_message_id: message.id,
      chaos_session_id: "continuation-source", transport_status: 200, runtime_status: "ok")
    sweep = StalledThreadSweep.create!(account: agent.account, chat: chat, message: message,
      outcome: "would_wake", quiet_minutes: 30)
    [ { follow_through_of: original }, { stalled_thread_sweep: sweep } ].each do |origin|
      interaction = AgentRuntimeInteraction.create!(**origin, agent: agent, chat: chat,
        trigger_kind: "conversation", started_at: Time.current, wake_source_kinds: [ "human" ])
      request = ExternalAgentResponseRequest.new(agent: agent, chat: chat, interaction: interaction)
      [ :request_text, :request_delta_text ].each do |builder|
        text = request.send(builder)
        assert_includes text, origin.key?(:follow_through_of) ? "FOLLOW-THROUGH CHECK" : "STALLED-THREAD CHECK"
        assert_includes text, "grants no new permissions"
        assert_includes text, "No person pressed anything for this run"
        refute_includes text, "This trigger is itself the user asking"
        refute_includes text, "default for this trigger is that you post a reply"
      end
    end
  end

  test "trigger transcript exposes authenticated attachment download paths" do
    agent = agents(:research_assistant)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Attached document")
    message = chat.messages.create!(role: "user", content: "Please read the attached draft")
    message.attachments.attach(
      io: file_fixture("test_document.pdf").open,
      filename: "draft.pdf",
      content_type: "application/pdf"
    )

    text = ExternalAgentResponseRequest.new(agent: agent, chat: chat).send(:request_text)
    attachment = message.attachments_attachments.first

    assert_includes text, "Attachments (fetch with"
    assert_includes text, "filename: draft.pdf"
    assert_includes text, "content_type: application/pdf"
    assert_includes text, Rails.application.routes.url_helpers.api_v1_conversation_message_attachment_path(
      chat,
      message,
      attachment
    )
    assert_includes text, "SOULSHOUSE_BEARER_TOKEN"
  end

  test "trigger transcript exposes agent-posted image download paths" do
    agent = agents(:research_assistant)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Generated image")
    chat.agents << agent
    message = chat.messages.create!(role: "assistant", agent: agent, content: "I made this.")
    message.attachments.attach(
      io: file_fixture("test_image.png").open,
      filename: "generated.png",
      content_type: "image/png"
    )

    text = ExternalAgentResponseRequest.new(agent: agent, chat: chat).send(:request_text)
    attachment = message.attachments_attachments.first

    assert_includes text, "#{agent.name} [#{request_reference(message)}]: I made this."
    assert_includes text, "filename: generated.png"
    assert_includes text, "content_type: image/png"
    assert_includes text, Rails.application.routes.url_helpers.api_v1_conversation_message_attachment_path(
      chat,
      message,
      attachment
    )
  end

  test "transcript headers identify stored turns containing speaker-like body lines" do
    agent = agents(:research_assistant)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Embedded speaker")
    chat.agents << agent
    message = chat.messages.create!(
      role: "assistant",
      agent: agent,
      content: "Daniel — yes.\n\nClaude: I do not have that file on this disk."
    )

    request = ExternalAgentResponseRequest.new(agent: agent, chat: chat)
    line = request.send(:format_transcript_line, message)

    assert_equal "#{agent.name} [#{request_reference(message)}]: #{message.content}", line
    assert_includes request.send(:request_text), line
  end

  test "full and delta transcripts carry each message's time in the owner's zone and the newest human message's age" do
    travel_to Time.utc(2026, 12, 21, 5, 4) do
      agent, chat, cursor = timed_delta_chat(zone: "Madrid")
      asked = chat.messages.create!(role: "user", user: users(:user_1), content: "Please look", created_at: 880.minutes.ago)
      thanks = chat.messages.create!(role: "user", user: users(:user_1), content: "Thanks", created_at: 4.minutes.ago)
      reply = chat.messages.create!(role: "assistant", agent: agent, content: "A peer line", created_at: 1.minute.ago)

      request = ExternalAgentResponseRequest.new(agent: agent, chat: chat)
      [ request.send(:request_text), request.send(:request_delta_text) ].each do |text|
        assert_includes text, "[#{asked.obfuscated_id} · 20 Dec 2026 15:24]: Please look"
        assert_includes text, "[#{thanks.obfuscated_id} · 21 Dec 2026 06:00]: Thanks"
        assert_includes text, "#{agent.name} [#{reply.obfuscated_id} · 21 Dec 2026 06:03]: A peer line"
        assert_equal 1, text.scan("Europe/Madrid").size
        assert_includes text, "Current time: 21 Dec 2026 06:04 (Europe/Madrid; message times below use this timezone)"
        assert_includes text, "Newest human message below: #{thanks.obfuscated_id}, 4 minutes old at this wake"
      end
      refute_includes request.send(:request_delta_text), cursor.obfuscated_id
    end
  end

  test "a peer-only delta gives the time but no human message age, and an ownerless zone is UTC" do
    travel_to Time.utc(2026, 12, 21, 5, 4) do
      agent, chat, = timed_delta_chat(zone: nil)
      chat.messages.create!(role: "assistant", agent: agent, content: "Peer only")

      delta = ExternalAgentResponseRequest.new(agent: agent, chat: chat).send(:request_delta_text)

      assert_includes delta, "Current time: 21 Dec 2026 05:04 (Etc/UTC;"
      refute_includes delta, "Newest human message"
    end
  end

  test "message ages are exact enough to tell minutes from a night" do
    request = ExternalAgentResponseRequest.new(agent: agents(:research_assistant), chat: nil)
    { -5 => "less than a minute", 59 => "less than a minute", 60 => "1 minute", 59.minutes => "59 minutes",
      880.minutes => "14 h 40 min", 48.hours => "2 days" }.each do |age, words|
      assert_equal words, request.send(:age_in_words, age)
    end
  end

  test "rich UI contributes only a compact summary to full and delta transcripts" do
    agent = agents(:research_assistant)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Rich transcript")
    chat.agents << agent
    spec = { "version" => 1, "root" => "table", "elements" => {
      "table" => { "type" => "Table", "props" => {
        "title" => "Large result", "columns" => [ "Value" ], "rows" => Array.new(200) { [ "secret-cell-" * 80 ] }
      } }
    } }
    message = chat.messages.create!(role: "assistant", agent: agent, content: "Here is the result.", rich_ui: spec)
    request = ExternalAgentResponseRequest.new(agent: agent, chat: chat)
    line = request.send(:format_transcript_line, message)
    assert_includes line, "1 cols × 200 rows"
    assert_includes line, "soulshouse-share show #{chat.to_param} #{message.to_param}"
    assert_not_includes line, "CHAT_ID MESSAGE_ID"
    assert_not_includes line, "secret-cell"
    assert_operator line.bytesize, :<, 500
    assert_includes request.send(:request_text), line
  end

  test "full transcript keeps recent messages within the runtime byte budget" do
    agent = agents(:research_assistant)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Long transcript")
    messages = 6.times.map do |index|
      chat.messages.create!(
        role: "user",
        content: "message-#{index}-#{("x" * 20_000)}"
      )
    end

    request = ExternalAgentResponseRequest.new(agent: agent, chat: chat)
    text = request.send(:request_text)

    assert_operator text.bytesize, :<, 90_000
    assert_includes text, "message-5-"
    refute_includes text, "message-0-"
    assert_match(/messages_omitted_before_window: [1-9]/, text)
    assert_equal messages.last.id, request.send(:computed_last_included_message_id)
  end

  # Pocket coverage (#1083) reads these: rows the run is certainly shown.
  test "shown message ids are the window rows, or only those also in the delta when one may be sent" do
    agent = agents(:research_assistant)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Shown rows")
    messages = 6.times.map { |index| chat.messages.create!(role: "user", content: "message-#{index}-#{"x" * 20_000}") }
    request = ExternalAgentResponseRequest.new(agent: agent, chat: chat)
    window = request.send(:full_window_messages).map(&:id)
    assert_not_includes window, messages.first.id
    assert_equal window, request.send(:shown_message_ids, nil)

    request.stub(:delta_messages, messages.first(5)) do
      shown = request.send(:shown_message_ids, "a delta")
      assert_equal window & messages.first(5).map(&:id), shown
      assert_not_includes shown, messages.last.id, "a row only in the full window isn't certainly shown"
      assert_not_includes shown, messages.first.id, "a row only in the delta isn't either"
    end
  end

  test "oversized latest message is truncated without breaking unicode" do
    agent = agents(:research_assistant)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Oversized message")
    message = chat.messages.create!(role: "user", content: "é" * 50_000)

    request = ExternalAgentResponseRequest.new(agent: agent, chat: chat)
    text = request.send(:request_text)

    assert text.valid_encoding?
    assert_operator text.bytesize, :<, 90_000
    assert_includes text, "Message truncated to fit the external runtime transcript budget"
    assert_equal message.id, request.send(:computed_last_included_message_id)
  end

  test "records runtime stdout and stderr when triggering external agent" do
    agent = agents(:research_assistant)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "External prompt")
    agent.update!(
      runtime: "external",
      uuid: SecureRandom.uuid_v7,
      endpoint_url: "https://agent.example.com",
      trigger_bearer_token: "tr_valid",
      health_state: "healthy",
      consecutive_health_failures: 0,
      turn_timeout_minutes: 1440
    )
    stub_request(:post, "https://agent.example.com/trigger")
      .with { |request| JSON.parse(request.body).fetch("timeout_secs") == 86400 }
      .to_return(
        status: 200,
        body: {
          status: "ok",
          returncode: 0,
          stdout: "runtime said hello",
          stderr: "runtime diagnostics",
          full_invocation_text: "SOUL\n\nLIVE REQUEST\n\nMEMORY"
        }.to_json
      )

    assert_difference "AgentRuntimeInteraction.count", 1 do
      chat.agents << agent
      chat.update!(manual_responses: true)
      ExternalAgentResponseRequest.new(agent: agent, chat: chat).call
    end

    interaction = AgentRuntimeInteraction.last
    assert_equal agent, interaction.agent
    assert_equal chat, interaction.chat
    assert_equal "conversation", interaction.trigger_kind
    assert_equal 200, interaction.transport_status
    assert_equal "ok", interaction.runtime_status
    assert_equal "runtime said hello", interaction.stdout
    assert_equal "runtime diagnostics", interaction.stderr
    assert_equal "SOUL\n\nLIVE REQUEST\n\nMEMORY", interaction.full_invocation_text
    refute_includes interaction.response_body.keys, "full_invocation_text"
  end

  test "a model the subscription no longer offers is named in the room, with no raw CLI text" do
    agent = agents(:research_assistant)
    chat = agent.account.chats.create!(model_id: "google/gemini-4-argon", title: "Withdrawn model")
    agent.update!(
      model_id: "google/gemini-4-argon",
      runtime: "external",
      uuid: SecureRandom.uuid_v7,
      endpoint_url: "https://agent.example.com",
      trigger_bearer_token: "tr_valid",
      health_state: "healthy",
      provider_auth_modes: { "gemini" => "oauth_account" },
      provider_connections: { "gemini" => { "status" => "connected" } }
    )
    chat.messages.create!(role: "user", user: users(:user_1), content: "Hello")
    stub_request(:post, "https://agent.example.com/trigger").to_return(
      status: 500,
      body: {
        status: "error",
        returncode: 1,
        stdout: "invalid model selection: model gemini-4-argon-medium is not recognized",
        error_kind: "model_unavailable",
        runtime_failure: { code: "antigravity_runtime_failed", message: "model gemini-4-argon-medium is not available on your plan" }
      }.to_json
    )

    assert_difference "chat.messages.count", 1 do
      chat.agents << agent unless chat.agents.exists?(agent.id)
      chat.update!(manual_responses: true)
      ExternalAgentResponseRequest.new(agent:, chat:).call
    end

    message = chat.messages.order(:created_at).last
    assert_equal agent, message.agent
    assert_includes message.content, "Gemini 4 Argon isn't available on #{agent.name}'s subscription right now"
    assert_includes message.content, Rails.application.routes.url_helpers.edit_account_agent_path(agent.account, agent, tab: "settings")
    assert_not_includes message.content, "not recognized"
    assert_equal "connected", agent.reload.provider_connection("gemini").fetch("status")
  end

  test "a model_unavailable tag the runtime's own failure doesn't bear out names no subscription (#1118)" do
    agent = agents(:research_assistant)
    chat = agent.account.chats.create!(model_id: "google/gemini-4-argon", title: "Tag only")
    agent.update!(
      model_id: "google/gemini-4-argon", runtime: "external", uuid: SecureRandom.uuid_v7,
      endpoint_url: "https://agent.example.com", trigger_bearer_token: "tr_valid", health_state: "healthy",
      provider_auth_modes: { "gemini" => "oauth_account" },
      provider_connections: { "gemini" => { "status" => "connected" } }
    )
    chat.messages.create!(role: "user", user: users(:user_1), content: "Hello")
    # The refusal words are only in stdout, which can quote the conversation;
    # the runtime's recorded failure is something else.
    stub_request(:post, "https://agent.example.com/trigger").to_return(
      status: 500,
      body: {
        status: "error", returncode: 1, error_kind: "model_unavailable",
        stdout: "invalid model selection: model gemini-4-argon-medium is not recognized",
        runtime_failure: { code: "runtime_error", message: "tool call exceeded its deadline" }
      }.to_json
    )
    chat.agents << agent unless chat.agents.exists?(agent.id)
    chat.update!(manual_responses: true)

    ExternalAgentResponseRequest.new(agent:, chat:).call

    refute chat.messages.where(role: "assistant").any? { |message| message.content.include?("subscription") }
    run = chat.agent_runtime_interactions.order(:id).last
    assert_not_equal "model_unavailable", run.failure_category
    refute_includes run.failure_reason.to_s, "subscription"
  end

  test "Kimi key rejection surfaces Code Console guidance without raw provider errors" do
    agent = agents(:research_assistant)
    agent.account.update!(moonshot_api_key: "dummy-code-key")
    agent.update!(
      model_id: "kimi-code/k3.1-pro", reasoning_effort: "default", runtime: "external",
      uuid: SecureRandom.uuid_v7, endpoint_url: "https://agent.example.com",
      trigger_bearer_token: "tr_valid", health_state: "healthy"
    )
    chat = agent.account.chats.create!(
      model_id: "openrouter/auto", manual_responses: true, agents: [ agent ]
    )
    stub_request(:post, "https://agent.example.com/trigger").to_return(
      status: 500,
      body: { status: "error", error_kind: "auth_expired", stderr: "private provider detail" }.to_json
    )

    assert_difference "chat.messages.count", 1 do
      result = ExternalAgentResponseRequest.new(agent: agent, chat: chat).call
      assert_equal 500, result[:status], result.inspect
    end

    message = chat.messages.order(:created_at).last
    assert_includes message.content, "Kimi Code Console"
    assert_includes message.content, "PAYG"
    assert_not_includes message.content, "private provider detail"
  end

  test "subscription authentication failures surface one system notice with no Settings link and no generic duplicate" do
    agent = agents(:research_assistant)
    chat = agent.account.chats.create!(model_id: "openai/gpt-5", title: "Expired subscription")
    agent.update!(
      model_id: "openai/gpt-5",
      runtime: "external",
      uuid: SecureRandom.uuid_v7,
      endpoint_url: "https://agent.example.com",
      trigger_bearer_token: "tr_valid",
      health_state: "healthy",
      provider_auth_modes: { "openai" => "oauth_account" },
      provider_connections: {
        "openai" => {
          "status" => "connected",
          "email" => "subscriber@example.com"
        }
      }
    )
    chat.agents << agent
    chat.update!(manual_responses: true)
    # Prior failure so this run is the 2nd in a streak (where RunFailureNoticeJob would otherwise post).
    AgentRuntimeInteraction.create!(
      agent: agent, chat: chat, trigger_kind: "conversation", requested_by: "souls.house",
      session_id: "prior", started_at: 10.minutes.ago, finished_at: 9.minutes.ago,
      run_id: SecureRandom.uuid, execution_state: "failed",
      provider: "openai", provider_auth_mode: "oauth_account"
    )
    stub_request(:post, "https://agent.example.com/trigger")
      .to_return(
        status: 500,
        body: {
          status: "error",
          returncode: 1,
          error_kind: "auth_expired"
        }.to_json
      )

    assert_difference -> { chat.messages.where(role: "system").count }, 1 do
      assert_no_difference -> { chat.messages.where(role: "assistant").count } do
        perform_enqueued_jobs only: RunFailureNoticeJob do
          ExternalAgentResponseRequest.new(agent: agent, chat: chat).call
        end
      end
    end

    message = chat.messages.where(role: "system").order(:id).last
    assert_nil message.agent_id
    assert_nil message.notice_link
    assert_includes message.content, "#{agent.name} couldn't respond: its provider sign-in has expired."
    assert_includes message.content, "An owner of #{agent.name}'s account can reconnect the sign-in in the resident's Settings."
    assert_not_includes message.content, "/agents/"
    assert_not_includes message.content, "401 Unauthorized"
    assert_equal "expired", agent.reload.provider_connection("openai").fetch("status")
    interaction = AgentRuntimeInteraction.order(:id).last
    assert_equal "oauth_account", interaction.provider_auth_mode
    assert_equal message.id, interaction.failure_notice_message_id
  end

  test "subscription limit creates a reset message and keeps the connection active" do
    agent = agents(:research_assistant)
    agent.update!(
      model_id: "x-ai/grok-build-0.1",
      runtime: "external",
      uuid: SecureRandom.uuid_v7,
      endpoint_url: "https://agent.example.com",
      trigger_bearer_token: "tr_valid",
      health_state: "healthy",
      provider_auth_modes: { "xai" => "oauth_account" },
      provider_connections: { "xai" => { "status" => "connected" } }
    )
    chat = agent.account.chats.create!(model_id: "x-ai/grok-build-0.1", title: "Exhausted subscription")
    chat.messages.create!(role: "user", user: users(:user_1), content: "Hello Grok")
    stub_request(:post, "https://agent.example.com/trigger").to_return(
      status: 429,
      body: {
        status: "error",
        error_kind: "subscription_limit",
        subscription_usage: {
          provider: "xai",
          status: "limited",
          windows: [
            {
              blocking: true,
              remaining_percent: 0,
              resets_at: 2.hours.from_now.iso8601
            }
          ]
        }
      }.to_json
    )

    assert_difference "chat.messages.count", 1 do
      chat.agents << agent unless chat.agents.exists?(agent.id)
      chat.update!(manual_responses: true)
      ExternalAgentResponseRequest.new(agent:, chat:).call
    end

    assert_includes chat.messages.order(:created_at).last.content, "Grok's subscription limit has been reached"
    assert_equal "connected", agent.reload.provider_connection("xai").fetch("status")
    assert_equal 429, AgentRuntimeInteraction.order(:created_at).last.transport_status
  end

  test "does not build a request_delta when persistent_session is disabled" do
    agent = agents(:research_assistant)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Delta prompt")
    chat.messages.create!(role: "user", content: "Hello")

    request = ExternalAgentResponseRequest.new(agent: agent, chat: chat)

    assert_nil request.send(:request_delta_text)
  end

  test "does not build a request_delta on the first turn even when persistent_session is enabled" do
    agent = agents(:research_assistant)
    agent.update!(persistent_session: true)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Delta prompt")
    chat.messages.create!(role: "user", content: "Hello")

    request = ExternalAgentResponseRequest.new(agent: agent, chat: chat)

    assert_nil request.send(:request_delta_text)
    assert_equal chat.messages.maximum(:id), request.send(:computed_last_included_message_id)
  end

  test "builds a request_delta containing only messages after the prior cursor" do
    agent = agents(:research_assistant)
    agent.update!(persistent_session: true)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Delta prompt")
    first = chat.messages.create!(role: "user", content: "First message")
    AgentRuntimeInteraction.create!(
      agent: agent, chat: chat, trigger_kind: "conversation", session_id: "s",
      requested_by: "test", started_at: 1.minute.ago, last_included_message_id: first.id,
      chaos_session_id: "chaos-1", transport_status: 200, runtime_status: "ok"
    )
    second = chat.messages.create!(role: "user", content: "Second message")

    request = ExternalAgentResponseRequest.new(agent: agent, chat: chat)
    delta = request.send(:request_delta_text)

    assert_includes delta, "LIVE SOULS.HOUSE TRANSCRIPT DELTA FROM DATABASE"
    assert_includes delta, "messages_after_cursor: #{first.id}"
    assert_includes delta, "message_count_included: 1"
    assert_includes delta, "Second message"
    refute_includes delta, "First message"
    assert_includes delta, "Treat these new messages as ground truth for recent conversation activity"
    assert_includes delta, "Current time:"
    refute_includes delta, "must post it to souls.house yourself before exiting"
    refute_includes delta, "Cross-room attention"
    assert_equal second.id, request.send(:computed_last_included_message_id)
  end

  test "failed runtime attempts do not advance the persistent transcript cursor" do
    agent = agents(:research_assistant)
    agent.update!(persistent_session: true)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Delta prompt")
    first = chat.messages.create!(role: "user", content: "First message")
    AgentRuntimeInteraction.create!(
      agent: agent, chat: chat, trigger_kind: "conversation", session_id: "s",
      requested_by: "test", started_at: 3.minutes.ago, finished_at: 2.minutes.ago,
      last_included_message_id: first.id, chaos_session_id: "chaos-1",
      transport_status: 200, runtime_status: "ok"
    )
    second = chat.messages.create!(role: "user", content: "Second message")
    AgentRuntimeInteraction.create!(
      agent: agent, chat: chat, trigger_kind: "conversation", session_id: "s",
      requested_by: "test", started_at: 1.minute.ago, finished_at: Time.current,
      last_included_message_id: second.id, chaos_session_id: "chaos-1",
      transport_status: 504, runtime_status: "timeout"
    )

    request = ExternalAgentResponseRequest.new(agent: agent, chat: chat)
    delta = request.send(:request_delta_text)

    assert_includes delta, "messages_after_cursor: #{first.id}"
    assert_includes delta, "Second message"
    assert_equal second.id, request.send(:computed_last_included_message_id)
  end

  test "persistent cursor records the exact delta snapshot even if a message arrives later" do
    agent = agents(:research_assistant)
    agent.update!(persistent_session: true)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Delta prompt")
    first = chat.messages.create!(role: "user", content: "First message")
    AgentRuntimeInteraction.create!(
      agent: agent, chat: chat, trigger_kind: "conversation", session_id: "s",
      requested_by: "test", started_at: 1.minute.ago, last_included_message_id: first.id,
      chaos_session_id: "chaos-1", transport_status: 200, runtime_status: "ok"
    )
    second = chat.messages.create!(role: "user", content: "Second message")

    request = ExternalAgentResponseRequest.new(agent: agent, chat: chat)
    delta = request.send(:request_delta_text)
    third = chat.messages.create!(role: "user", content: "Arrived after prompt snapshot")

    assert_includes delta, "Second message"
    refute_includes delta, "Arrived after prompt snapshot"
    assert_equal second.id, request.send(:computed_last_included_message_id)
    assert_operator third.id, :>, request.send(:computed_last_included_message_id)
  end

  test "sends an empty delta block with zero count when no new messages exist since the cursor" do
    agent = agents(:research_assistant)
    agent.update!(persistent_session: true)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Delta prompt")
    only = chat.messages.create!(role: "user", content: "Only message")
    AgentRuntimeInteraction.create!(
      agent: agent, chat: chat, trigger_kind: "conversation", session_id: "s",
      requested_by: "test", started_at: 1.minute.ago, last_included_message_id: only.id,
      chaos_session_id: "chaos-1", transport_status: 200, runtime_status: "ok"
    )

    request = ExternalAgentResponseRequest.new(agent: agent, chat: chat)
    delta = request.send(:request_delta_text)

    assert_includes delta, "message_count_included: 0"
    assert_includes delta, "_No new messages._"
    assert_equal only.id, request.send(:computed_last_included_message_id)
  end

  test "call sends persistent_session and request_delta, and records usage and session fields on resume" do
    agent = agents(:research_assistant)
    agent.update!(
      runtime: "external",
      uuid: SecureRandom.uuid_v7,
      endpoint_url: "https://agent.example.com",
      trigger_bearer_token: "tr_valid",
      health_state: "healthy",
      consecutive_health_failures: 0,
      persistent_session: true
    )
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Delta prompt")
    first = chat.messages.create!(role: "user", content: "First message")
    AgentRuntimeInteraction.create!(
      agent: agent, chat: chat, trigger_kind: "conversation", session_id: "s",
      requested_by: "test", started_at: 2.minutes.ago, finished_at: 1.minute.ago,
      last_included_message_id: first.id, chaos_session_id: "chaos-1",
      transport_status: 200, runtime_status: "ok"
    )
    second = chat.messages.create!(role: "user", content: "Second message")

    stub = stub_request(:post, "https://agent.example.com/trigger")
      .with do |http_request|
        body = JSON.parse(http_request.body)
        body["persistent_session"] == true &&
          body["request_delta"].to_s.include?("Second message") &&
          !body["request_delta"].to_s.include?("First message") &&
          body["request"].to_s.include?("First message")
      end
      .to_return(
        status: 200,
        body: {
          status: "ok",
          chaos_session_id: "chaos-123",
          session_resumed: true,
          fresh_fallback: false,
          usage: { "input_tokens" => 10, "cached_input_tokens" => 5, "output_tokens" => 3 }
        }.to_json
      )

    chat.agents << agent
    chat.update!(manual_responses: true)
    ExternalAgentResponseRequest.new(agent: agent, chat: chat).call

    assert_requested stub
    interaction = AgentRuntimeInteraction.last
    assert_equal second.id, interaction.last_included_message_id
    assert_equal "chaos-123", interaction.chaos_session_id
    assert interaction.session_resumed
    assert_not interaction.fresh_fallback
    assert_equal 10, interaction.input_tokens
    assert_equal 5, interaction.cached_input_tokens
    assert_equal 3, interaction.output_tokens
  end

  test "conversation full and resumed delta requests include active house notices" do
    agent = agents(:research_assistant)
    agent.update!(persistent_session: true)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Notice delta")
    first = chat.messages.create!(role: "user", content: "First")
    AgentRuntimeInteraction.create!(
      agent: agent, chat: chat, trigger_kind: "conversation", session_id: "s",
      requested_by: "test", started_at: 1.minute.ago, last_included_message_id: first.id,
      chaos_session_id: "chaos-1", transport_status: 200, runtime_status: "ok"
    )
    Notice.create!(
      scope: "account",
      account: agent.account,
      notice_type: "announcement",
      body: "Conversation notice",
      expires_at: 1.day.from_now
    )

    request = ExternalAgentResponseRequest.new(agent: agent, chat: chat)

    assert_includes request.send(:request_text), "Conversation notice"
    assert_includes request.send(:request_delta_text), "Conversation notice"
  end


  test "a dictated message's voice recording is listed with a download path in the transcript" do
    agent = agents(:research_assistant)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Voice")
    message = chat.messages.create!(role: "user", user: users(:confirmed_user), content: "Okay, so we can merge this.")
    message.audio_recording.attach(io: StringIO.new("audio"), filename: "recording.webm", content_type: "audio/webm")

    text = ExternalAgentResponseRequest.new(agent: agent, chat: chat).send(:request_text)

    assert_includes text, "recording.webm (voice recording; the message text is its edited transcript)"
    assert_includes text, "authenticated_download_path: /api/v1/conversations/#{chat.to_param}/messages/#{message.to_param}/attachments/#{message.audio_recording_attachment.id}"
  end

  test "conversation metadata names the room for a home resident once the account has rooms" do
    agent = agents(:research_assistant)
    life = agent.account.rooms.create!(name: "Life")
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Roomed", room: life)

    metadata = ExternalAgentResponseRequest.new(agent: agent, chat: chat).send(:conversation_metadata)

    assert_includes metadata, "- room: Life"
  end

  test "conversation metadata names Main for a home resident's room-less conversation, once rooms exist" do
    agent = agents(:research_assistant)
    agent.account.rooms.create!(name: "Life")
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Unroomed")

    metadata = ExternalAgentResponseRequest.new(agent: agent, chat: chat).send(:conversation_metadata)

    assert_includes metadata, "- room: Main"
  end

  test "conversation metadata uses the account's name and description for Main" do
    agent = agents(:research_assistant)
    agent.account.rooms.create!(name: "Life")
    agent.account.update!(main_room_name: "General", main_room_description: "builds and everything else")
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Unroomed")

    metadata = ExternalAgentResponseRequest.new(agent: agent, chat: chat).send(:conversation_metadata)

    assert_includes metadata, "- room: General (use this room when: builds and everything else)"
  end

  test "a configured Main is named in metadata even when it is the account's only room" do
    agent = agents(:research_assistant)
    agent.account.rooms.destroy_all
    agent.account.update!(main_room_name: "Build", main_room_description: "technical work")
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Only Main")

    metadata = ExternalAgentResponseRequest.new(agent: agent, chat: chat).send(:conversation_metadata)

    assert_includes metadata, "- room: Build (use this room when: technical work)"
  end

  test "conversation metadata has no room line while the account has no rooms at all" do
    agent = agents(:research_assistant)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "No rooms yet")

    metadata = ExternalAgentResponseRequest.new(agent: agent, chat: chat).send(:conversation_metadata)

    refute_includes metadata, "- room:"
  end

  test "conversation metadata names the room for a seated guest resident too" do
    agent = agents(:research_assistant)
    guest_account = accounts(:team_account)
    build = guest_account.rooms.create!(name: "Build")
    guest_account.guest_memberships.create!(agent: agent, added_by: users(:user_1))
    chat = guest_account.chats.create!(model_id: "openrouter/auto", title: "Guest room", agents: [ agent ], room: build)

    metadata = ExternalAgentResponseRequest.new(agent: agent, chat: chat).send(:conversation_metadata)

    assert_includes metadata, "- room: Build"
  end

  test "conversation metadata has no room line in an account the resident is not a guest of" do
    agent = agents(:research_assistant)
    other_account = accounts(:team_account)
    other_account.rooms.create!(name: "Build")
    chat = other_account.chats.create!(model_id: "openrouter/auto", title: "Former guest room")

    metadata = ExternalAgentResponseRequest.new(agent: agent, chat: chat).send(:conversation_metadata)

    refute_includes metadata, "- room:"
  end

  test "the room line carries the room's use-this-room-when, on one line" do
    agent = agents(:research_assistant)
    build = agent.account.rooms.create!(name: "Build", description: "technical work:\nPRs, deploys, bugs")
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Roomed", room: build)

    metadata = ExternalAgentResponseRequest.new(agent: agent, chat: chat).send(:conversation_metadata)

    assert_includes metadata, "- room: Build (use this room when: technical work: PRs, deploys, bugs)"
  end

  # Account practices (JWdlRY): a run reads the practices of the account the
  # conversation is in. A guest reads its host's lines, not its home's, in
  # both the fresh request and a resumed session's delta.
  test "a guest's run carries its host's practices and not its home's, fresh and resumed" do
    agent = agents(:research_assistant)
    home = agent.account
    host = accounts(:team_account)
    host.guest_memberships.create!(agent: agent, added_by: users(:user_1))
    AccountPractice.add!(account: home, text: "Home rule: archive finished threads.", by: users(:user_1))
    AccountPractice.add!(account: host, text: "Finished threads get the done tag. Don't archive them.", by: users(:user_1))
    agent.update!(persistent_session: true)
    chat = host.chats.create!(model_id: "openrouter/auto", title: "Guest thread", agents: [ agent ])
    first = chat.messages.create!(role: "user", content: "Hello guest")
    AgentRuntimeInteraction.create!(
      agent: agent, chat: chat, trigger_kind: "conversation", session_id: "s",
      requested_by: "test", started_at: 1.minute.ago, last_included_message_id: first.id,
      chaos_session_id: "chaos-practices", transport_status: 200, runtime_status: "ok"
    )
    chat.messages.create!(role: "user", content: "Is this thread done?")

    request = ExternalAgentResponseRequest.new(agent: agent, chat: chat)
    [ :request_text, :request_delta_text ].each do |builder|
      text = request.send(builder)
      assert_includes text, "## Practices of #{host.name}", builder
      assert_includes text, "- Finished threads get the done tag. Don't archive them.", builder
      refute_includes text, "Home rule", builder
      refute_includes text, "## Practices of #{home.name}", builder
    end

    home_chat = home.chats.create!(model_id: "openrouter/auto", title: "Home thread", agents: [ agent ])
    home_text = ExternalAgentResponseRequest.new(agent: agent, chat: home_chat).send(:request_text)
    assert_includes home_text, "- Home rule: archive finished threads."
    refute_includes home_text, "done tag"
  end

  test "an edit reaches a resumed session on its next turn" do
    agent = agents(:research_assistant)
    agent.update!(persistent_session: true)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Practice edit")
    first = chat.messages.create!(role: "user", content: "First")
    AgentRuntimeInteraction.create!(
      agent: agent, chat: chat, trigger_kind: "conversation", session_id: "s",
      requested_by: "test", started_at: 1.minute.ago, last_included_message_id: first.id,
      chaos_session_id: "chaos-practice-edit", transport_status: 200, runtime_status: "ok"
    )
    chat.messages.create!(role: "user", content: "Second")
    refute_includes ExternalAgentResponseRequest.new(agent: agent, chat: chat).send(:request_delta_text), "## Practices of"

    AccountPractice.add!(account: agent.account, text: "Mark finished threads done.", by: users(:user_1))

    assert_includes ExternalAgentResponseRequest.new(agent: agent, chat: chat).send(:request_delta_text),
      "- Mark finished threads done."
  end

  def request_reference(message)
    "#{message.obfuscated_id} · #{message.created_at.utc.strftime("%-d %b %Y %H:%M")}"
  end

  # A persistent chat whose first message the session has already seen.
  def timed_delta_chat(zone:)
    agent = agents(:research_assistant)
    agent.update!(persistent_session: true)
    agent.account.owner.profile.update!(timezone: zone)
    chat = agent.account.chats.create!(model_id: "openrouter/auto", title: "Timed transcript")
    chat.agents << agent
    cursor = chat.messages.create!(role: "user", user: users(:user_1), content: "Seen already", created_at: 2.days.ago)
    AgentRuntimeInteraction.create!(
      agent: agent, chat: chat, trigger_kind: "conversation", session_id: "s",
      requested_by: "test", started_at: 1.day.ago, last_included_message_id: cursor.id,
      chaos_session_id: "chaos-1", transport_status: 200, runtime_status: "ok"
    )
    [ agent, chat, cursor ]
  end

end
