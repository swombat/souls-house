require "test_helper"

class AgentsControllerTest < ActionDispatch::IntegrationTest

  setup do
    @user = users(:user_1)
    @account = accounts(:personal_account)
    @agent = agents(:research_assistant)
    @agent.update_columns(runtime: "deprecated")

    # Enable agents feature
    Setting.instance.update!(allow_agents: true)

    # Sign in user
    post login_path, params: {
      email_address: @user.email_address,
      password: "password123"
    }
    assert_redirected_to root_path
  end

  test "Telegram settings expose only aggregate unlinked arrival information" do
    received_at = Time.utc(2026, 11, 6, 11, 0)
    @agent.update_columns(telegram_unlinked_messages_count: 7, telegram_unlinked_last_received_at: received_at)
    get edit_account_agent_path(@account, @agent), headers: {
      "X-Inertia" => "true",
      "X-Inertia-Version" => ViteRuby.digest,
      "X-Inertia-Partial-Component" => "agents/edit",
      "X-Inertia-Partial-Data" => "telegram_configuration"
    }
    assert_response :success
    configuration = response.parsed_body.dig("props", "telegram_configuration")
    assert_equal 7, configuration.fetch("unlinked_messages_count")
    assert_equal received_at, Time.iso8601(configuration.fetch("unlinked_last_received_at"))
    assert_equal %w[configured reads_all_group_messages unlinked_last_received_at unlinked_messages_count username], configuration.keys.sort
    assert_not response.parsed_body.fetch("props").key?("telegram_deep_link")
  end

  test "unlinked arrival settings cannot be read through another account" do
    get edit_account_agent_path(@account, agents(:other_account_agent))
    assert_response :not_found
  end

  test "guest-only partial skips resident cards catalog and journal-stat jobs" do
    Agents::ResidentDirectory.stub :new, ->(*) { flunk "guest-only refresh built resident cards" } do
      Agents::ModelCatalogue.stub :grouped, -> { flunk "guest-only refresh built model catalog" } do
        assert_no_enqueued_jobs only: AgentJournalStatsJob do
        get account_agents_path(@account), headers: {
          "X-Inertia" => "true",
          "X-Inertia-Version" => ViteRuby.digest,
          "X-Inertia-Partial-Component" => "agents/index",
          "X-Inertia-Partial-Data" => "guest_memberships,away_memberships,guest_candidates,can_end_guest_memberships"
        }
          assert_response :success
        end
      end
    end
    props = response.parsed_body.fetch("props")
    assert props.key?("guest_candidates")
    assert props.key?("can_end_guest_memberships")
    assert_not props.key?("agents")
    assert_not props.key?("grouped_models")
  end

  test "agents-only partial still evaluates the requested resident cards" do
    sentinel = [ { id: "synthetic", name: "Requested card" } ]
    directory = Struct.new(:call).new(sentinel)
    Agents::ResidentDirectory.stub :new, ->(*) { directory } do
      get account_agents_path(@account), headers: {
        "X-Inertia" => "true",
        "X-Inertia-Version" => ViteRuby.digest,
        "X-Inertia-Partial-Component" => "agents/index",
        "X-Inertia-Partial-Data" => "agents"
      }
      assert_response :success
    end
    assert_equal "Requested card", response.parsed_body.dig("props", "agents", 0, "name")
    assert_not response.parsed_body.fetch("props").key?("grouped_models")
  end

  test "a sessions-only partial counts this account's running sessions without building the cards" do
    resident = @account.agents.where.not(id: @agent.id).first || @agent
    AgentRuntimeInteraction.create!(agent: resident, trigger_kind: "wake", started_at: Time.current,
      run_id: SecureRandom.uuid, execution_state: "running")
    Agents::ResidentDirectory.stub :new, ->(*) { flunk "a sessions refresh built resident cards" } do
      get account_agents_path(@account), headers: {
        "X-Inertia" => "true",
        "X-Inertia-Version" => ViteRuby.digest,
        "X-Inertia-Partial-Component" => "agents/index",
        "X-Inertia-Partial-Data" => "active_sessions"
      }
      assert_response :success
    end
    sessions = response.parsed_body.dig("props", "active_sessions")
    assert_equal({ "chat" => 0, "telegram" => 0, "other" => 1 }, sessions.fetch(resident.to_param))
    assert sessions.keys.all? { |id| @account.agents.find_by_obfuscated_id(id) }, "only this account's residents"
  end

  test "birth claims funding atomically and a second birth creates no resident key or job" do
    attrs = { name: "House birth", system_prompt: "Synthetic seed", model_id: HouseInference::Offering::DEEPSEEK_MODEL_ID }
    assert_difference [ "Agent.count", "ApiKey.count", "HouseInferenceGrant.count" ], 1 do
      assert_enqueued_with(job: ProvisionAgentJob) do
        post account_agents_path(@account), params: { agent: attrs }
      end
    end
    assert_no_difference [ "Agent.count", "ApiKey.count", "HouseInferenceGrant.count" ] do
      assert_no_enqueued_jobs do
        post account_agents_path(@account), params: { agent: attrs.merge(name: "Second house birth") }
      end
    end
    assert_redirected_to new_account_agent_path(@account)
  end

  test "house funding is an explicit model choice and a second resident rolls back" do
    patch account_agent_path(@account, @agent), params: { agent: { model_id: HouseInference::Offering::DEEPSEEK_MODEL_ID } }
    assert_redirected_to account_agents_path(@account)
    assert_equal @agent.id, HouseInferenceGrant.find_by!(user: @user).agent_id
    other = agents(:code_reviewer)
    previous = other.model_id
    patch account_agent_path(@account, other), params: { agent: { model_id: HouseInference::Offering::DEEPSEEK_MODEL_ID } }
    assert_redirected_to edit_account_agent_path(@account, other)
    assert_equal previous, other.reload.model_id
    get edit_account_agent_path(@account, @agent)
    assert_equal 10.0, inertia_shared_props.dig("house_allowance", "remaining_usd")
  end

  test "turn timeout is editable and rejects values outside one minute to one day" do
    @agent.update_columns(runtime: "external")
    patch account_agent_path(@account, @agent), params: { agent: { turn_timeout_minutes: 1440 } }
    assert_redirected_to account_agents_path(@account)
    assert_equal 1440, @agent.reload.turn_timeout_minutes

    patch account_agent_path(@account, @agent), params: { agent: { turn_timeout_minutes: 1441 } }
    assert_equal 1440, @agent.reload.turn_timeout_minutes
  end

  test "edit lazily exposes memory summary endpoint but not admin history" do
    marker = "core memory marker #{SecureRandom.hex(4)}"
    AgentMemory.create!(agent: @agent, content: marker, memory_type: :core)
    Agents::MemoryArchive.stub(:new, ->(*) { flunk "Edit must not scan archives" }) do
      get edit_account_agent_path(@account, @agent), params: { tab: "memory" }
    end
    assert_response :success
    assert_equal account_agent_memory_overview_path(@account, @agent), inertia_shared_props["memory_overview_url"]
    assert_nil inertia_shared_props["memory_history_url"]
    assert_equal "memory", inertia_shared_props["active_tab"]
    assert_not inertia_shared_props.key?("memories"), "the edit page no longer carries memory rows"
    assert_not_includes response.body, marker
  end

  test "edit gives the conversation-models form the server's limit (#601)" do
    get edit_account_agent_path(@account, @agent), params: { tab: "settings" }
    assert_response :success
    assert_equal Agent::ModelSwitching::MAX_SWITCHABLE_MODELS, inertia_shared_props["max_switchable_models"]
  end

  test "resident URLs are canonical and old links retain their query" do
    assert_equal "/accounts/#{@account.to_param}/residents", account_agents_path(@account)
    get "/accounts/#{@account.to_param}/agents", params: { create: true }
    assert_redirected_to "#{account_agents_url(@account)}?create=true"
    get "/accounts/#{@account.to_param}/agents/#{@agent.to_param}/edit", params: { tab: "integrations" }
    assert_redirected_to "#{edit_account_agent_url(@account, @agent)}?tab=integrations"
  end

  test "directory sorts active, disabled and deprecated residents with names within each group" do
    @agent.update_columns(runtime: "external", active: true, name: "Z Active", scheduled_wakes_enabled: true, heartbeat_wakes_per_day: 8)
    agents(:code_reviewer).update_columns(runtime: "external", active: false, name: "A Disabled")
    agents(:inactive_agent).update_columns(runtime: "deprecated", active: true, name: "A Deprecated")
    get account_agents_path(@account)
    rows = inertia_shared_props.fetch("agents")
    active = rows.index { |row| row["id"] == @agent.to_param }
    disabled = rows.index { |row| row["id"] == agents(:code_reviewer).to_param }
    deprecated = rows.index { |row| row["id"] == agents(:inactive_agent).to_param }
    assert_operator active, :<, disabled
    assert_operator disabled, :<, deprecated
    assert rows[active]["scheduled_wakes_enabled"]
    assert_equal 8, rows[active]["heartbeat_wakes_per_day"]
  end

  test "should get index" do
    get account_agents_path(@account)
    assert_response :success
  end

  test "index replaces token totals with private aggregate counts and queues journal refresh" do
    @agent.update_columns(runtime: "external", journal_entry_stats: { "count" => 7, "status" => "measured" })
    vault = Mnemodyne::Vault.create!(agent: @agent)
    memory = vault.nodes.create!(node_type: "memory", content: "Do not disclose this", is_dormant: true)
    need = vault.nodes.create!(node_type: "need", content: "Private need")
    vault.edges.create!(source: memory, target: need, edge_type: "relates_to_need")
    other_vault = Mnemodyne::Vault.create!(agent: agents(:other_account_agent))
    other_memory = other_vault.nodes.create!(node_type: "memory", content: "Another private memory")
    other_need = other_vault.nodes.create!(node_type: "need", content: "Another private need")
    other_vault.edges.create!(source: other_memory, target: other_need, edge_type: "relates_to_need")
    other_vault.edges.create!(source: other_memory, target: other_need, edge_type: "theme")

    assert_enqueued_with(job: AgentJournalStatsJob, args: [ @agent.id ]) do
      get account_agents_path(@account)
    end
    row = inertia_shared_props.fetch("agents").find { |item| item.fetch("id") == @agent.to_param }
    assert_equal 2, row.fetch("mnemodyne_node_count")
    assert_equal 1, row.fetch("mnemodyne_edge_count")
    assert_equal 7, row.dig("journal_entry_stats", "count")
    assert_not row.key?("memory_token_summary")
    assert_not row.key?("system_prompt")
    assert_equal 14, row.fetch("activity").length
    assert_equal true, row.fetch("active")
    assert_not_includes response.body, "Do not disclose this"
    assert_not_includes response.body, "Another private memory"
  end

  test "index creation link redirects to the creation wizard" do
    get account_agents_path(@account, create: true)

    assert_redirected_to new_account_agent_path(@account)
  end

  test "index exposes subscription metadata for OAuth residents" do
    @agent.update!(
      model_id: "x-ai/grok-build-0.1",
      runtime: "external",
      health_state: "healthy",
      provider_auth_modes: { "xai" => "oauth_account" },
      provider_connections: { "xai" => { "status" => "connected" } }
    )

    get account_agents_path(@account)

    agent = inertia_shared_props.fetch("agents").find { |item| item.fetch("id") == @agent.to_param }
    subscription = agent.fetch("provider_subscription")
    assert_equal "xai", subscription.fetch("provider")
    assert_equal "oauth_account", subscription.fetch("auth_mode")
    assert_equal "connected", subscription.dig("connection", "status")
  end

  test "index offers subscription reconnect only to the account owner, who the reconnect endpoints allow" do
    get account_agents_path(@account)
    assert_equal true, inertia_shared_props.fetch("can_manage_provider_subscription")

    sign_in users(:existing_user)
    account = accounts(:team_account)
    assert_not account.owned_by?(users(:existing_user))
    get account_agents_path(account)
    assert_response :success
    @inertia_props = nil
    assert_equal false, inertia_shared_props.fetch("can_manage_provider_subscription")
  end

  test "should get new agent wizard" do
    HouseInference::Offering.stub(:configured?, true) do
      get new_account_agent_path(@account)
    end

    assert_response :success
    assert_equal @account.to_param, inertia_shared_props.dig("account", "id")
    assert_equal HouseInference::Offering::DEFAULT_MODEL_ID, inertia_shared_props.fetch("default_model_id")
    assert_equal "house/claude-haiku-5.5", inertia_shared_props.fetch("default_model_id")
    house_models = inertia_shared_props.fetch("grouped_models").fetch("On the house")
    assert_equal [ "house/claude-haiku-5.5", "house/deepseek-v4.1-flash" ], house_models.pluck("model_id")
    top_models = inertia_shared_props.fetch("grouped_models").fetch("Top Models")
    assert_includes top_models.pluck("model_id"), "openai/gpt-6.3-astra"
    assert_includes top_models.pluck("model_id"), "google/gemini-3.8-flash"
  end

  test "new wizard says which key each model needs and whether this user may add one" do
    get new_account_agent_path(@account)

    assert_response :success
    assert_equal true, inertia_shared_props.fetch("can_manage_ai_credentials")
    assert_equal @account.ai_api_keys_configured.stringify_keys, inertia_shared_props.fetch("ai_api_keys_configured")
    models = inertia_shared_props.fetch("grouped_models").values.flatten.index_by { |m| m.fetch("model_id") }
    assert_nil models.fetch("house/claude-haiku-5.5").fetch("key_provider")
    assert models.values.any? { |m| m.fetch("key_provider") == "openrouter" }
    models.each_value do |model|
      expected = Agents::ModelCatalogue.key_provider(model.fetch("model_id"))
      expected.nil? ? assert_nil(model.fetch("key_provider")) : assert_equal(expected, model.fetch("key_provider"))
    end
  end

  test "a key sent with a birth is saved to the account before the resident is created" do
    @account.update_columns(anthropic_api_key: nil)
    assert_difference "Agent.count", 1 do
      post account_agents_path(@account), params: {
        agent: { name: "Keyed resident", system_prompt: "You are helpful", model_id: "openrouter/auto" },
        provider_key: { provider: "anthropic", value: "  sk-ant-synthetic-test  " }
      }
    end

    assert_equal "sk-ant-synthetic-test", @account.reload.anthropic_api_key
    assert_redirected_to onboarding_account_agent_path(@account, Agent.last)
  end

  test "a birth key for an unknown provider is refused and nothing is created" do
    assert_no_difference "Agent.count" do
      post account_agents_path(@account), params: {
        agent: { name: "Keyed resident", system_prompt: "You are helpful", model_id: "openrouter/auto" },
        provider_key: { provider: "nonesuch", value: "synthetic" }
      }
    end
    assert_redirected_to new_account_agent_path(@account)
  end

  test "birth without a model defaults to house inference" do
    HouseInference::Offering.stub(:configured?, true) do
      assert_difference [ "Agent.count", "ApiKey.count", "HouseInferenceGrant.count" ], 1 do
        assert_enqueued_with(job: ProvisionAgentJob) do
          post account_agents_path(@account), params: {
            agent: { name: "Default house birth", system_prompt: "Synthetic seed" }
          }
        end
      end
    end

    agent = Agent.last
    assert_equal HouseInference::Offering::DEFAULT_MODEL_ID, agent.model_id
    assert_equal "house/claude-haiku-5.5", agent.model_id
    assert_equal agent.id, HouseInferenceGrant.find_by!(user: @user).agent_id
    assert_redirected_to onboarding_account_agent_path(@account, agent)
  end

  test "a new resident can choose DeepSeek on the house instead of the default" do
    HouseInference::Offering.stub(:configured?, true) do
      post account_agents_path(@account), params: {
        agent: { name: "Open weights birth", system_prompt: "Synthetic seed", model_id: HouseInference::Offering::DEEPSEEK_MODEL_ID }
      }
    end

    agent = Agent.last
    assert_equal "house/deepseek-v4.1-flash", agent.model_id
    assert_equal agent.id, HouseInferenceGrant.find_by!(user: @user).agent_id
  end

  test "an existing DeepSeek resident keeps its model, and switching house models keeps the same allowance" do
    @agent.update_columns(model_id: HouseInference::Offering::DEEPSEEK_MODEL_ID)
    grant = HouseInferenceGrant.create!(user: @user, agent: @agent)

    get edit_account_agent_path(@account, @agent)
    assert_equal "house/deepseek-v4.1-flash", @agent.reload.model_id

    patch account_agent_path(@account, @agent), params: { agent: { model_id: HouseInference::Offering::HAIKU_MODEL_ID } }
    assert_redirected_to account_agents_path(@account)
    assert_equal "house/claude-haiku-5.5", @agent.reload.model_id
    assert_equal @agent.id, grant.reload.agent_id
    assert_equal 1, HouseInferenceGrant.where(user: @user).count
  end

  test "new resident default falls back when the user has a funded resident in another account" do
    @agent.update_columns(model_id: HouseInference::Offering::DEEPSEEK_MODEL_ID)
    grant = HouseInferenceGrant.create!(user: @user, agent: @agent)

    HouseInference::Offering.stub(:configured?, true) do
      assert_personal_birth_default(accounts(:team_account))
    end

    assert_equal @agent.id, grant.reload.agent_id
    assert_equal HouseInference::Offering::DEEPSEEK_MODEL_ID, @agent.reload.model_id
  end

  test "new resident default falls back for members without credential permission" do
    sign_in users(:existing_user)
    account = accounts(:team_account)
    assert_not account.ai_credentials_manageable_by?(users(:existing_user))

    HouseInference::Offering.stub(:configured?, true) do
      assert_personal_birth_default(account)
    end
  end

  test "new resident default falls back when house inference is not configured" do
    HouseInference::Offering.stub(:configured?, false) do
      assert_personal_birth_default(@account)
    end
  end

  test "an unassigned house grant still allows the house default" do
    HouseInferenceGrant.create!(user: @user)

    HouseInference::Offering.stub(:configured?, true) do
      get new_account_agent_path(@account)
    end

    assert_response :success
    assert_equal HouseInference::Offering::DEFAULT_MODEL_ID, inertia_shared_props.fetch("default_model_id")
  end

  test "should create born-hosted agent" do
    assert_difference [ "Agent.count", "ApiKey.count" ], 1 do
      assert_enqueued_with(job: ProvisionAgentJob) do
        post account_agents_path(@account), params: {
          agent: {
            name: "Created Test Agent",
            system_prompt: "You are helpful",
            model_id: "openrouter/auto",
            scheduled_wakes_enabled: true
          }
        }
      end
    end

    agent = Agent.last
    assert_equal "openrouter/auto", agent.model_id
    assert_nil HouseInferenceGrant.find_by(agent: agent)
    assert_equal "Created Test Agent", agent.name
    assert_equal @account, agent.account
    assert_equal "provisioning", agent.runtime
    assert_predicate agent.birth_committed_at, :present?
    assert_predicate agent.provisioning_started_at, :present?
    assert_predicate agent.trigger_bearer_token, :present?
    assert_equal agent, agent.outbound_api_key.agent
    assert_redirected_to onboarding_account_agent_path(@account, agent)
    follow_redirect!
    assert_response :success
    assert_equal agent.to_param, inertia_shared_props.fetch("agent").fetch("id")
  end

  test "with new residents on their own server, birth is refused visibly and nothing is created" do
    Setting.instance.update!(new_residents_on_vm: true, vm_resident_limit: 5)
    get new_account_agent_path(@account)
    assert_equal Agents::VmBirthPolicy.current.refusal, inertia_shared_props.fetch("vm_birth_refusal")
    assert_no_difference [ "Agent.count", "ApiKey.count", "AgentPlacement.count" ] do
      assert_no_enqueued_jobs only: ProvisionAgentJob do
        post account_agents_path(@account), params: {
          agent: { name: "Not here", system_prompt: "You are helpful", model_id: "openrouter/auto" }
        }
      end
    end
    assert_redirected_to new_account_agent_path(@account)
  end

  test "should fail to create agent with missing name" do
    assert_no_difference "Agent.count" do
      post account_agents_path(@account), params: {
        agent: {
          name: "",
          system_prompt: "You are helpful",
          model_id: "openrouter/auto"
        }
      }
    end

    assert_redirected_to new_account_agent_path(@account)
  end

  test "blank soul seed requires an explicit open beginning" do
    assert_no_difference [ "Agent.count", "ApiKey.count" ] do
      post account_agents_path(@account), params: {
        agent: {
          name: "Unconfirmed Blank Agent",
          system_prompt: "",
          model_id: "openrouter/auto"
        }
      }
    end

    assert_redirected_to new_account_agent_path(@account)
  end

  test "explicit open beginning creates a born-hosted agent" do
    assert_difference [ "Agent.count", "ApiKey.count" ], 1 do
      post account_agents_path(@account), params: {
        agent: {
          name: "Open Beginning Agent",
          system_prompt: "",
          model_id: "openrouter/auto",
          open_beginning: true
        }
      }
    end

    agent = Agent.last
    assert_predicate agent, :born_hosted?
    assert_equal "", agent.system_prompt
    assert_redirected_to onboarding_account_agent_path(@account, agent)
  end

  test "should get edit" do
    get edit_account_agent_path(@account, @agent)
    assert_response :success
  end

  test "edit renders the sub-agent catalog props" do
    get edit_account_agent_path(@account, @agent)

    catalog = @agent.subagent_catalog
    assert_equal catalog.options.as_json, inertia_shared_props["subagent_catalog"]
    assert_equal catalog.providers.as_json, inertia_shared_props["subagent_providers"]
    # The reason is nil whenever the catalog has options, which depends on the
    # cached model catalogs; Minitest 6 needs assert_nil for that case.
    if catalog.empty_reason.nil?
      assert_nil inertia_shared_props["subagent_catalog_empty_reason"]
    else
      assert_equal catalog.empty_reason, inertia_shared_props["subagent_catalog_empty_reason"]
    end
  end

  test "edit shows the resident's reflexes read-only, forgotten ones included" do
    kept = @agent.reflexes.create!(name: "Clock", shape: "Does the post state a time?", reminder: "Read the hook.")
    gone = @agent.reflexes.create!(name: "Old", shape: "Does it apologise?", reminder: "Say what happened.")
    gone.discard
    chat = @account.chats.create!(title: "Reflexes", model_id: "openrouter/auto")
    message = chat.messages.create!(role: "assistant", agent: @agent, content: "It is noon.")
    kept.judgments.create!(message: message, score: 0.9, offered: true)

    get edit_account_agent_path(@account, @agent)

    props = inertia_shared_props["reflexes"]
    assert_equal ReflexCheck.enabled_for?(@agent), props["enabled"]
    assert_equal Reflex::MAX_KEPT, props["max_kept"]
    clock, old = props["items"]
    assert_equal [ "Clock", "Does the post state a time?", "Read the hook.", 1, 1 ],
      clock.values_at("name", "shape", "reminder", "judged_count", "offered_count")
    assert clock["last_offered_at"].present?
    assert_equal "Old", old["name"]
    assert old["discarded_at"].present?
  end

  test "edit shows each session the reflexes judged on its posts" do
    offered = @agent.reflexes.create!(name: "Review ask", shape: "Does the post open a PR?", reminder: "Tag Mira.")
    quiet = @agent.reflexes.create!(name: "Clock", shape: "Does the post state a time?", reminder: "Read the hook.")
    chat = @account.chats.create!(title: "Reflexes", model_id: "openrouter/auto")
    interaction = @agent.agent_runtime_interactions.create!(chat: chat, trigger_kind: "conversation", started_at: Time.current)
    post = chat.messages.create!(role: "assistant", agent: @agent, content: "PR #555 is up.",
      runtime_interaction: interaction)
    offered.judgments.create!(message: post, score: 0.96, offered: true)
    quiet.judgments.create!(message: post, score: 0.1, offered: false)

    get edit_account_agent_path(@account, @agent)

    card = inertia_shared_props["interactions"].find { |i| i["id"] == interaction.to_param }
    reflexes = card["reflexes"]
    assert_equal 2, reflexes["judged_count"]
    assert_equal [ [ "Review ask", "Tag Mira.", 0.96, post.obfuscated_id, "PR #555 is up." ] ],
      reflexes["offered"].map { |o| o.values_at("name", "reminder", "score", "message_id", "excerpt") }
  end

  test "a private conversation's runs don't change the edit page for someone outside it" do
    chat = @account.chats.create!(title: "Open", model_id: "openrouter/auto")
    @agent.agent_runtime_interactions.create!(chat: chat, trigger_kind: "conversation", started_at: 1.hour.ago)
    get edit_account_agent_path(@account, @agent)
    before = inertia_shared_props.values_at("interactions", "interactions_pagination")

    secret = @account.chats.create!(title: "Secret", model_id: "openrouter/auto", private: true)
    @agent.agent_runtime_interactions.create!(chat: secret, trigger_kind: "conversation", started_at: Time.current)
    refute secret.visible_to?(@user)

    get edit_account_agent_path(@account, @agent)
    assert_equal before, inertia_shared_props.values_at("interactions", "interactions_pagination")
  end

  test "a private run in a house the viewer has lost stays off the edit page, participant row or not" do
    get edit_account_agent_path(@account, @agent)
    before = inertia_shared_props.values_at("interactions", "interactions_pagination")

    house = Account.team.where.not(id: Membership.where(user: @user).select(:account_id)).first!
    secret = house.chats.create!(title: "Guest secret", model_id: "openrouter/auto", private: true)
    ChatParticipant.record!(chat: secret, user: @user, source: "creator")
    run = @agent.agent_runtime_interactions.create!(chat: secret, trigger_kind: "conversation", started_at: Time.current)
    refute house.memberships.exists?(user: @user)

    get edit_account_agent_path(@account, @agent)
    assert_equal before, inertia_shared_props.values_at("interactions", "interactions_pagination")

    # The same participant, still a confirmed member of the house, sees it.
    house.memberships.create!(user: @user, role: "member", confirmed_at: Time.current)
    get edit_account_agent_path(@account, @agent)
    assert_includes inertia_shared_props["interactions"].map { |i| i["id"] }, run.to_param
  end

  test "edit says whether the account's plan includes sub-agents" do
    get edit_account_agent_path(@account, @agent)
    assert_equal false, inertia_shared_props["subagents_available"], "Companions has none"

    @account.update!(granted_plan: "colleagues")
    @inertia_props = nil
    get edit_account_agent_path(@account, @agent)
    assert_equal true, inertia_shared_props["subagents_available"]

    ResidentEntitlement.create!(agent: @agent, account: @account, source: "stripe", state: "held", tier: "work")
    @inertia_props = nil
    get edit_account_agent_path(@account, @agent)
    assert_equal false, inertia_shared_props["subagents_available"], "the resident's own plan must be in force"
  end

  test "edit exposes provider subscription setup for a supported hosted agent" do
    @agent.update!(
      model_id: "openai/gpt-5",
      runtime: "external",
      health_state: "healthy",
      provider_auth_modes: { "openai" => "oauth_account" },
      provider_connections: {
        "openai" => {
          "status" => "connected",
          "email" => "subscriber@example.com"
        }
      }
    )

    get edit_account_agent_path(@account, @agent), params: { tab: "settings" }

    subscription = inertia_shared_props.fetch("provider_subscription")
    assert_equal @agent.to_param, subscription.fetch("id")
    assert_equal "openai", subscription.fetch("provider")
    assert_equal "oauth_account", subscription.fetch("auth_mode")
    assert_equal "subscriber@example.com", subscription.dig("connection", "email")
    assert_equal true, inertia_shared_props.fetch("can_manage_provider_subscription")
  end

  test "edit exposes Claude clamping setup for a hosted Anthropic agent" do
    @agent.update!(
      model_id: "anthropic/claude-opus-4.7",
      runtime: "external",
      health_state: "healthy"
    )

    get edit_account_agent_path(@account, @agent), params: { tab: "settings" }

    subscription = inertia_shared_props.fetch("provider_subscription")
    assert_equal "anthropic", subscription.fetch("provider")
    assert_equal "Claude", subscription.fetch("provider_name")
    assert_equal "api_key", subscription.fetch("auth_mode")
    assert_equal true, subscription.fetch("available")
  end

  test "edit exposes Antigravity clamping setup for a hosted Gemini agent" do
    @agent.update!(
      model_id: "google/gemini-3.7-flash",
      runtime: "external",
      health_state: "healthy"
    )

    get edit_account_agent_path(@account, @agent), params: { tab: "settings" }

    subscription = inertia_shared_props.fetch("provider_subscription")
    assert_equal "gemini", subscription.fetch("provider")
    assert_equal "Google AI", subscription.fetch("provider_name")
    assert_equal "api_key", subscription.fetch("auth_mode")
    assert_equal true, subscription.fetch("available")
  end

  test "edit hides the hosting tab and its diagnostics from owners who are not site admins" do
    @agent.update!(runtime: "external", health_state: "unhealthy")
    assert_not @user.is_site_admin?

    get edit_account_agent_path(@account, @agent)

    assert_equal false, inertia_shared_props.fetch("can_view_hosting")
    assert_nil inertia_shared_props["hosting_diagnostics_url"]
  end

  test "edit omits provider subscription setup for deprecated inline agents" do
    @agent.update!(model_id: "openai/gpt-5", runtime: "deprecated")

    get edit_account_agent_path(@account, @agent), params: { tab: "settings" }

    assert_nil inertia_shared_props["provider_subscription"]
  end

  test "edit includes paginated interaction costs with chat context" do
    chat = @account.chats.create!(model_id: "openrouter/auto", title: "Dad cost investigation")
    AgentRuntimeInteraction.create!(
      agent: @agent,
      chat: chat,
      trigger_kind: "conversation",
      requested_by: "souls.house conversation",
      started_at: Time.current,
      telemetry_schema_version: 1,
      chaos_telemetry_status: "detailed",
      usage_scope: "invocation",
      usage_complete: true,
      provider: "anthropic",
      model: "claude-fable-5",
      session_outcome: "resumed",
      prompt_mode: "delta",
      uncached_input_tokens: 100,
      cache_creation_input_tokens: 20,
      cache_read_input_tokens: 500,
      output_tokens: 30,
      stdout: "diagnostic answer",
      stderr: "runtime warning",
      chaos_session_id: "chaos-process-123",
      selected_prompt_bytes: 12_345
    )

    get edit_account_agent_path(@account, @agent), params: { tab: "interactions" }

    interaction = inertia_shared_props.fetch("interactions").first
    assert_equal "Dad cost investigation", interaction["chat_title"]
    assert_equal "Conversation · Resumed · delta prompt", interaction["summary"]
    assert_equal 500, interaction.dig("tokens", "cache_read_input_tokens")
    assert_equal "diagnostic answer", interaction["stdout"]
    assert_equal "runtime warning", interaction["stderr"]
    assert_equal "chaos-process-123", interaction["chaos_session_id"]
    assert_equal 12_345, interaction["selected_prompt_bytes"]
    assert_equal 4_000, interaction["output_capture_limit_chars"]
    assert_equal 1, inertia_shared_props.dig("interactions_pagination", "count")
  end

  test "the runs tab says why the house refused a scheduled run before dispatch" do
    AgentRuntimeInteraction.create!(
      agent: @agent, trigger_kind: "wake", requested_by: "souls.house scheduled wake", session_id: "w",
      started_at: 2.minutes.ago, finished_at: 1.minute.ago, transport_status: 412, runtime_status: "error",
      response_body: { "status" => "error", "error_kind" => "needs_setup", "error" => "Edit the resident and set up credentials." }
    )

    get edit_account_agent_path(@account, @agent), params: { tab: "interactions" }

    interaction = inertia_shared_props.fetch("interactions").first
    assert_equal "Edit the resident and set up credentials.", interaction["setup_refusal"]
    assert_not interaction.key?("response_body")
  end

  test "interaction costs are reverse chronological and paginated" do
    26.times do |index|
      AgentRuntimeInteraction.create!(
        agent: @agent,
        trigger_kind: "wake",
        requested_by: "Wake #{index}",
        started_at: index.minutes.ago,
        created_at: index.minutes.ago
      )
    end

    get edit_account_agent_path(@account, @agent), params: { tab: "interactions" }

    first_page = inertia_shared_props.fetch("interactions")
    assert_equal 25, first_page.size
    assert_equal "Wake 0", first_page.first["requested_by"]
    assert_equal 2, inertia_shared_props.dig("interactions_pagination", "pages")

    get edit_account_agent_path(@account, @agent), params: { tab: "interactions", page: 2 }
    @inertia_props = nil

    second_page = inertia_shared_props.fetch("interactions")
    assert_equal 1, second_page.size
    assert_equal "Wake 25", second_page.first["requested_by"]
  end

  test "edit includes interaction costs grouped by day" do
    AgentRuntimeInteraction.create!(
      agent: @agent,
      trigger_kind: "wake",
      started_at: Time.zone.local(2026, 7, 22, 12),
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

    get edit_account_agent_path(@account, @agent), params: { tab: "costs" }

    report = inertia_shared_props.fetch("cost_report")
    assert_equal "0.00225", report["total_amount_usd"]
    assert_equal "2026-07-22", report.dig("days", 0, "date")
  end

  test "edit does not load docker filesystem diagnostics inline" do
    Agents::FilesystemDump.stub(:new, ->(*) { raise "filesystem dump should be loaded asynchronously" }) do
      Agents::Sandbox.stub(:new, ->(*) { raise "sandbox status should be loaded asynchronously" }) do
        get edit_account_agent_path(@account, @agent)
      end
    end

    assert_response :success
  end

  test "should update agent" do
    patch account_agent_path(@account, @agent), params: {
      agent: {
        name: "Updated Name",
        system_prompt: "Updated prompt"
      }
    }

    assert_redirected_to account_agents_path(@account)
    @agent.reload
    assert_equal "Updated Name", @agent.name
    assert_equal "Updated prompt", @agent.system_prompt
  end

  test "update persists subagents_enabled and subagent_models" do
    @account.update!(granted_plan: "colleagues") # sub-agents come with Colleagues
    patch account_agent_path(@account, @agent), params: {
      agent: {
        subagents_enabled: true,
        subagent_models: [ "openrouter:deepseek/deepseek-v4-pro-0813", " openrouter:deepseek/deepseek-v4-pro-0813 " ]
      }
    }

    assert_redirected_to account_agents_path(@account)
    @agent.reload
    assert @agent.subagents_enabled?
    assert_equal [ "openrouter:deepseek/deepseek-v4-pro-0813" ], @agent.subagent_models
  end

  test "update sets and clears the effort of an alternative model" do
    @agent.update!(model_id: "anthropic/claude-opus-5.5", switchable_model_ids: [ "anthropic/claude-fable-5.1" ])
    [ { "anthropic/claude-fable-5.1" => "max" }, {} ].each do |efforts|
      patch account_agent_path(@account, @agent), params: { agent: { model_efforts: efforts } }, as: :json
      assert_equal efforts, @agent.reload.model_efforts
    end
  end

  test "update clears the sub-agent allowlist when the form sends an empty list" do
    @account.update!(granted_plan: "colleagues")
    @agent.update!(subagents_enabled: true, subagent_models: [ "openrouter:deepseek/deepseek-v4-pro-0813" ])

    patch account_agent_path(@account, @agent),
      params: { agent: { subagents_enabled: false, subagent_models: [] } }, as: :json

    @agent.reload
    assert_not @agent.subagents_enabled?
    assert_equal [], @agent.subagent_models
  end

  test "a rejected sub-agent allowlist returns to the Sub-agents tab with the error" do
    @account.update!(granted_plan: "colleagues")
    patch account_agent_path(@account, @agent), params: {
      agent: { subagents_enabled: true, subagent_models: [ "openrouter:bad?" ] }
    }

    assert_redirected_to edit_account_agent_path(@account, @agent, tab: "subagents")
    assert_not @agent.reload.subagents_enabled?
  end

  test "deletion disables and preserves the resident and private memory" do
    @agent.update_columns(runtime: "external", birth_committed_at: Time.current, scheduled_wakes_enabled: true, heartbeat_wakes_per_day: 8)
    vault = Mnemodyne::Vault.create!(agent: @agent)
    node = vault.nodes.create!(node_type: "memory", content: "Preserve this")
    assert_no_difference [ "Agent.count", "Mnemodyne::Node.count", "Mnemodyne::Vault.count" ] do
      delete account_agent_path(@account, @agent)
    end

    assert_redirected_to account_agents_path(@account)
    assert_not @agent.reload.active?
    assert @agent.scheduled_wakes_enabled?
    assert_equal 8, @agent.heartbeat_wakes_per_day
    assert_equal "Preserve this", node.reload.content
    assert_no_difference "Agent.count" do
      delete account_agent_path(@account, @agent)
    end
    patch account_agent_path(@account, @agent), params: { agent: { active: true } }
    assert @agent.reload.active?
  end

  test "born-hosted soul seed is write-once while display metadata remains editable" do
    @agent.update!(system_prompt: "The committed beginning")
    @agent.update!(
      birth_committed_at: Time.current,
      runtime: "provisioning"
    )

    patch account_agent_path(@account, @agent), params: {
      agent: {
        name: "New display label",
        system_prompt: "A replacement beginning",
        colour: "emerald"
      }
    }

    assert_redirected_to account_agents_path(@account)
    @agent.reload
    assert_equal "New display label", @agent.name
    assert_equal "The committed beginning", @agent.system_prompt
    assert_equal "emerald", @agent.colour
  end

  test "should scope agents to current account" do
    other_agent = agents(:other_account_agent)

    get edit_account_agent_path(@account, other_agent)
    assert_response :not_found
  end

  test "agents blocked when disabled" do
    Setting.instance.update!(allow_agents: false)

    get account_agents_path(@account)
    assert_redirected_to root_path
    assert_match(/disabled/, flash[:alert])
  end

  test "should require authentication" do
    delete logout_path

    get account_agents_path(@account)
    assert_response :redirect
  end

  test "ignores retired enabled_tools input and preserves historical settings" do
    original_tools = @agent.enabled_tools
    patch account_agent_path(@account, @agent), params: {
      agent: {
        enabled_tools: [ "DeletedTool" ]
      }
    }

    assert_redirected_to account_agents_path(@account)
    @agent.reload
    assert_equal original_tools, @agent.enabled_tools
  end

  test "external agent update allows display name and model changes but ignores self-managed identity params" do
    @agent.update!(name: "Hosted Researcher", model_id: "openrouter/auto")
    @agent.update_column(:voice_id, "original-voice")
    @agent.update!(runtime: "external", uuid: SecureRandom.uuid_v7)

    voices = %w[original-voice changed-voice].map { |id| ElevenLabsVoices::Voice.new(voice_id: id, name: id, description: "", labels: {}, preview_url: nil) }
    ElevenLabsVoices.stub(:catalogue, voices) do
      patch account_agent_path(@account, @agent), params: {
        agent: {
          name: "Browser Rename",
          system_prompt: "Changed prompt",
          model_id: "openai/gpt-5.2",
          voice_id: "changed-voice",
          paused: true,
          colour: "emerald"
        }
      }
    end

    assert_redirected_to account_agents_path(@account)
    @agent.reload
    assert_equal "Browser Rename", @agent.name
    assert_not_equal "Changed prompt", @agent.system_prompt
    assert_equal "openai/gpt-5.2", @agent.model_id
    assert_equal "changed-voice", @agent.voice_id
    assert_equal "emerald", @agent.colour
    assert @agent.paused?
  end

  test "external model update confirms the account notice and fresh orientation" do
    @agent.update_columns(runtime: "external", health_state: "healthy", uuid: SecureRandom.uuid_v7)

    assert_difference "Notice.count", 1 do
      assert_enqueued_with(job: ModelChangeOrientationJob, args: [ @agent.id, "openai/gpt-5.2" ]) do
        patch account_agent_path(@account, @agent), params: {
          agent: { model_id: "openai/gpt-5.2" }
        }
      end
    end

    assert_redirected_to account_agents_path(@account)
    assert_includes flash[:notice], "account-wide notice"
    assert_includes flash[:notice], "fresh orientation"
    assert_equal @user, Notice.last.created_by
  end

  test "unavailable resident model update promises the standing notice rather than an orientation" do
    @agent.update_columns(runtime: "offline", health_state: "healthy", uuid: SecureRandom.uuid_v7)

    patch account_agent_path(@account, @agent), params: {
      agent: { model_id: "openai/gpt-5.2" }
    }

    assert_redirected_to account_agents_path(@account)
    assert_includes flash[:notice], "account-wide notice"
    assert_includes flash[:notice], "next activation"
    refute_includes flash[:notice], "requested a fresh orientation"
  end

  test "unhealthy resident model update promises the standing notice rather than an orientation" do
    @agent.update_columns(runtime: "external", health_state: "unhealthy", uuid: SecureRandom.uuid_v7)

    patch account_agent_path(@account, @agent), params: {
      agent: { model_id: "openai/gpt-5.2" }
    }

    assert_redirected_to account_agents_path(@account)
    assert_includes flash[:notice], "account-wide notice"
    assert_includes flash[:notice], "next activation"
    refute_includes flash[:notice], "requested a fresh orientation"
  end

  test "external agent can enable persistent sessions" do
    @agent.update!(runtime: "external", uuid: SecureRandom.uuid_v7)

    patch account_agent_path(@account, @agent), params: {
      agent: { persistent_session: true }
    }

    assert_redirected_to account_agents_path(@account)
    assert @agent.reload.persistent_session?
  end

  test "external agent can enable a persistent wake session" do
    @agent.update!(runtime: "external", uuid: SecureRandom.uuid_v7)

    patch account_agent_path(@account, @agent), params: {
      agent: { persistent_wake_session: true }
    }

    assert_redirected_to account_agents_path(@account)
    assert @agent.reload.persistent_wake_session?
  end

  test "external agent can disable scheduled wakes" do
    @agent.update!(runtime: "external", uuid: SecureRandom.uuid_v7)

    patch account_agent_path(@account, @agent), params: {
      agent: { scheduled_wakes_enabled: false }
    }

    assert_redirected_to account_agents_path(@account)
    assert_not @agent.reload.scheduled_wakes_enabled?
  end

  test "deprecated agent can retain disabled scheduling intent" do
    assert @agent.deprecated?

    patch account_agent_path(@account, @agent), params: {
      agent: { scheduled_wakes_enabled: false }
    }

    assert_redirected_to account_agents_path(@account)
    assert_not @agent.reload.scheduled_wakes_enabled?
  end

  test "external agent can set heartbeat wakes per day" do
    @agent.update!(runtime: "external", uuid: SecureRandom.uuid_v7)

    patch account_agent_path(@account, @agent), params: {
      agent: { heartbeat_wakes_per_day: 1 }
    }

    assert_redirected_to account_agents_path(@account)
    assert_equal 1, @agent.reload.heartbeat_wakes_per_day
  end

  test "souls.house-hosted agent can set heartbeat wakes per day" do
    patch account_agent_path(@account, @agent), params: {
      agent: { heartbeat_wakes_per_day: 2 }
    }

    assert_redirected_to account_agents_path(@account)
    assert_equal 2, @agent.reload.heartbeat_wakes_per_day
  end

  test "should fail with duplicate name in same account" do
    existing = @account.agents.create!(name: "Unique Test Agent")

    assert_no_difference "Agent.count" do
      post account_agents_path(@account), params: {
          agent: {
            name: "Unique Test Agent",
            model_id: "openrouter/auto",
            open_beginning: true
        }
      }
    end

    assert_redirected_to new_account_agent_path(@account)
  end

  test "create should audit" do
    assert_difference "AuditLog.count" do
      post account_agents_path(@account), params: {
          agent: {
            name: "Audited Agent",
            model_id: "openrouter/auto",
            open_beginning: true
        }
      }
    end

    audit = AuditLog.last
    assert_equal "create_agent", audit.action
    assert_equal @user, audit.user
  end

  test "update should audit" do
    assert_difference "AuditLog.count" do
      patch account_agent_path(@account, @agent), params: {
        agent: { name: "Audit Test Name" }
      }
    end

    audit = AuditLog.last
    assert_equal "update_agent", audit.action
    assert_equal @user, audit.user
  end

  test "disabling should audit" do
    assert_difference "AuditLog.count" do
      delete account_agent_path(@account, @agent)
    end

    audit = AuditLog.last
    assert_equal "disable_agent", audit.action
    assert_equal @user, audit.user
  end

  test "member can edit team agent" do
    sign_in users(:existing_user)

    get edit_account_agent_path(accounts(:team_account), agents(:other_account_agent))

    assert_response :success
  end

  private

  def assert_personal_birth_default(account)
    expected_model = Chat::MODELS.first.fetch(:model_id)
    get new_account_agent_path(account)
    assert_response :success
    assert_equal expected_model, inertia_shared_props.fetch("default_model_id")

    assert_no_difference "HouseInferenceGrant.count" do
      assert_difference "Agent.count", 1 do
        post account_agents_path(account), params: {
          agent: { name: "Personal default birth", system_prompt: "Synthetic seed" }
        }
      end
    end
    agent = Agent.last
    assert_equal expected_model, agent.model_id
    assert_nil HouseInferenceGrant.find_by(agent: agent)
    assert_redirected_to onboarding_account_agent_path(account, agent)
  end

end
