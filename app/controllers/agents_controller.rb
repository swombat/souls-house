class AgentsController < ApplicationController

  include AgentSettingsParams

  require_feature_enabled :agents
  before_action :set_agent, only: [ :edit, :update, :destroy ]

  def index
    if params[:create].present?
      redirect_to new_account_agent_path(current_account)
      return
    end

    render inertia: "agents/index", props: {
      resident_import_url: current_account.owned_by?(Current.user) ? import_account_agents_path(current_account) : nil,
      github_resident_import_url: GithubResidentImport.requestable_by?(current_account, Current.user) ? new_account_github_resident_import_path(current_account) : nil,
      # Directory-only hints must not rebuild cards or claim journal-stat jobs.
      agents: -> { Agents::ResidentDirectory.new(current_account).call },
      # Light on purpose: the spinners reload this alone (ResidentSessions).
      active_sessions: -> { ResidentSessions.by_agent(current_account.agents) },
      can_end_guest_memberships: current_account.owned_by?(Current.user),
      # The reconnect endpoints require the account owner; offer the button to the same people.
      can_manage_provider_subscription: current_account.owned_by?(Current.user),
      # Each seat carries what the account it sits in has shared with it.
      guest_memberships: Agents::GuestSharedIntegrations.new(current_account.guest_memberships.includes(:account, agent: :account).order(:created_at)).as_json,
      former_guests_with_commitments: -> { CommitmentPresentation.former_guests(account: current_account, routes: helpers) },
      away_memberships: -> { away_seats.with_rhythms(Agents::GuestSharedIntegrations.new(away_memberships).as_json) },
      # The away seats' spinners, reloaded with active_sessions (ResidentSessions).
      away_sessions: -> { away_seats.sessions },
      guest_candidates: GuestMembership.candidates_for(account: current_account, user: Current.user)
        .includes(:account).by_name.map { |agent| { id: agent.to_param, name: agent.name, home_account_name: agent.account.name } },
      grouped_models: -> { grouped_models },
      colour_options: Agent::VALID_COLOURS,
      icon_options: Agent::VALID_ICONS,
      account: current_account.as_json
    }
  end

  def new
    render inertia: "agents/new", props: {
      grouped_models: grouped_models,
      resident_import_url: current_account.owned_by?(Current.user) ? import_account_agents_path(current_account) : nil,
      github_resident_import_url: GithubResidentImport.requestable_by?(current_account, Current.user) ? new_account_github_resident_import_path(current_account) : nil,
      default_model_id: Agents::HostedBirth.default_model_id(account: current_account, creator: Current.user),
      vm_birth_refusal: Billing::BirthGate.wizard_refusal(current_account) || Agents::VmBirthPolicy.current.refusal(kind: :birth),
      colour_options: Agent::VALID_COLOURS,
      icon_options: Agent::VALID_ICONS,
      ai_api_keys_configured: current_account.ai_api_keys_configured,
      can_manage_ai_credentials: current_account.ai_credentials_manageable_by?(Current.user),
      billing: -> { birth_billing_props },
      trial: -> { native_app? ? nil : Billing::Trial.as_json_for(current_account) },
      account: current_account.as_json
    }
  end

  def create
    attrs = birth_params
    open_beginning = ActiveModel::Type::Boolean.new.cast(attrs.delete(:open_beginning))
    return if birth_provider_key_refused?
    @agent = Agents::HostedBirth.new(
      account: current_account,
      creator: Current.user,
      attributes: attrs,
      open_beginning: open_beginning
    ).create!
    audit("create_agent", @agent, **agent_audit_data(attrs))
    redirect_to onboarding_account_agent_path(current_account, @agent), notice: "#{@agent.name} is being prepared"
  rescue ActiveRecord::RecordInvalid => e
    redirect_to new_account_agent_path(current_account),
                inertia: { errors: e.record.errors.to_hash }
  rescue Agents::HostedProvisioning::ConfigurationError => e
    redirect_to new_account_agent_path(current_account),
                inertia: { errors: { base: [ e.message ] } }
  end

  def edit
    interaction_data = nil
    load_interactions = -> {
      interaction_data ||= pagy(:offset, viewer_runtime_interactions.includes(:chat).recent, limit: 25)
    }
    catalog = nil
    load_catalog = -> { catalog ||= @agent.subagent_catalog }
    render inertia: "agents/edit", props: {
      portability: -> { portability_props },
      agent: -> { @agent.as_json },
      can_manage_allowance_brake: Agents::AllowanceBrake.manageable_by?(@agent.account, Current.user),
      can_manage_account_admin: @agent.account.owned_by?(Current.user) && !@agent.account.personal?,
      can_manage_essential: Agents::AllowanceBrake.manageable_by?(current_account, Current.user),
      house_allowance: -> { HouseInference::Allowance.presentation(@agent) },
      billing_hold: -> { billing_hold_props },
      subagent_catalog: -> { load_catalog.call.options },
      subagent_providers: -> { load_catalog.call.providers },
      subagent_catalog_empty_reason: -> { load_catalog.call.empty_reason },
      subagents_available: -> { @agent.subagents_available? },
      plan_offer: -> { @agent.plan_offer_status },
      reflexes: -> { reflexes_props },
      commitments: -> { commitments_props },
      # Count/provider partials must not mint another registration token.
      telegram_deep_link: InertiaRails.optional { @agent.telegram_configured? ? @agent.telegram_deep_link_for(Current.user) : nil },
      telegram_configuration: -> {
        {
          configured: @agent.telegram_configured?,
          username: @agent.telegram_bot_username,
          reads_all_group_messages: @agent.telegram_reads_all_group_messages,
          unlinked_messages_count: @agent.telegram_unlinked_messages_count,
          unlinked_last_received_at: @agent.telegram_unlinked_last_received_at
        }
      },
      telegram_subscriber_count: -> { @agent.telegram_subscriptions.active.count },
      telegram_groups: -> { TelegramGroupPresentation.list(@agent, account: current_account) },
      can_manage_telegram_groups: -> { current_account.owned_by?(Current.user) },
      grouped_models: -> { grouped_models },
      max_switchable_models: Agent::ModelSwitching::MAX_SWITCHABLE_MODELS,
      colour_options: Agent::VALID_COLOURS,
      icon_options: Agent::VALID_ICONS,
      active_tab: params[:tab],
      local_dev_endpoint_mode: Agents::Config.publish_ports?,
      identity_export_url: identity_export_account_agent_path(current_account, @agent),
      avatar_path: avatar_account_agent_path(current_account, @agent),
      voice: -> { voice_props },
      memory_overview_url: account_agent_memory_overview_path(current_account, @agent),
      memory_history_url: Current.user.is_site_admin? ? history_account_agent_memory_overview_path(current_account, @agent) : nil,
      # The Hosting tab is site-admin only; owners get health, Restart and the
      # subscription on Settings.
      can_view_hosting: Current.user.is_site_admin?,
      can_restart_runtime: current_account.owned_by?(Current.user) && @agent.externally_hosted?,
      hosting_diagnostics_url: Current.user.is_site_admin? ? account_agent_hosting_diagnostics_path(current_account, @agent) : nil,
      runtime_observability_url: Current.user&.is_site_admin? ? admin_agent_runtime_path(@agent) : nil,
      sandbox_recreation_url: account_agent_sandbox_recreation_path(current_account, @agent),
      provider_subscription: -> { Agents::ProviderSubscriptionPresentation.call(@agent) },
      hosting_location: -> { Agents::HostingLocation.call(@agent) },
      service_connections: -> { service_connections_for_agent },
      shared_connections: -> { shared_connections_for_agent },
      can_decide_guest_access: -> { current_account.owned_by?(Current.user) },
      can_manage_provider_subscription: -> { current_account.ai_credentials_manageable_by?(Current.user) },
      resident_api_keys: -> { resident_api_keys_props },
      # #690: the owner's paid-fallback card; the card hides itself while the
      # house hasn't switched the feature on.
      paid_fallback_url: -> { current_account.owned_by?(Current.user) ? account_agent_fallback_policy_path(current_account, @agent) : nil },
      hook_expectations_url: -> { current_account.owned_by?(Current.user) ? account_agent_hook_expectations_path(current_account, @agent) : nil },
      visits_url: -> { current_account.owned_by?(Current.user) && @agent.external? ? account_agent_visits_path(current_account, @agent) : nil },
      interactions: -> { interactions_props(load_interactions.call.last) },
      interactions_pagination: -> { pagy_to_hash(load_interactions.call.first) },
      cost_report: -> { AgentInteractionCostReport.new(agent: @agent).call.merge(wake_sources: AgentWakeSourceReport.new(agent: @agent).call) },
      account: current_account.as_json
    }
  end

  def update
    attrs = agent_params
    model_changed = attrs.key?(:model_id) && attrs[:model_id] != @agent.model_id

    @agent.update_settings!(attrs, by: Current.user)
    audit("update_agent", @agent, **agent_audit_data(attrs))
    redirect_to account_agents_path(current_account), notice: update_notice(model_changed)
  rescue ActiveRecord::RecordInvalid => e
    tab = "subagents" if e.record.errors.attribute_names.intersect?(%i[subagents_enabled subagent_models])
    tab ||= "settings" if e.record.errors.attribute_names.intersect?(%i[switchable_model_ids model_efforts])
    redirect_to edit_account_agent_path(current_account, @agent, tab: tab),
                inertia: { errors: e.record.errors.to_hash }
  end

  def destroy
    # Retain the DELETE route for old clients, but never destroy a resident here.
    # Keep scheduling preferences, identity, memory and history for re-enabling.
    @agent.update!(active: false)
    audit("disable_agent", @agent)
    redirect_to account_agents_path(current_account), notice: "Resident disabled. Their history and files are preserved."
  end

  private

  def away_memberships
    @away_memberships ||= GuestMembership.where(agent: current_account.agents).includes(:account, agent: :account).order(:created_at).to_a
  end

  def away_seats
    @away_seats ||= Agents::AwaySeats.new(away_memberships, user: Current.user, routes: helpers)
  end

  # A private conversation's runs are left out before pagination for anyone
  # outside it (eKmnrJ, Mira #1089), so this page's rows, counts and
  # pagination are what they would be without the conversation. Inside it
  # means a participant row *and* current confirmed membership in the
  # chat's own account: a resident's runs in a guest house stay hidden from
  # someone who has since lost that house.
  def viewer_runtime_interactions
    runs = @agent.agent_runtime_interactions
    runs.where(chat_id: nil).or(runs.where(chat_id: viewer_readable_chats.select(:id)))
  end

  def viewer_readable_chats
    Chat.where(private: false).or(
      Chat.visible_to(Current.user).where(account_id: Current.user.confirmed_accounts.select(:id))
    )
  end

  # Sessions with the reflexes their posts were judged against: the ones
  # offered (name, score, the post) and a count of the rest. Whether the
  # resident then acted on an offer is not recorded, so it is not shown.
  def interactions_props(interactions)
    judgments = Reflex::Judgment.joins(:message)
      .where(messages: { runtime_interaction_id: interactions.map(&:id), chat_id: viewer_readable_chats.select(:id) })
      .includes(:reflex, message: :chat).order(:id).group_by { |j| j.message.runtime_interaction_id }
    interactions.map do |interaction|
      rows = judgments.fetch(interaction.id, [])
      offered = rows.select(&:offered)
      interaction.as_session_json.merge(
        reflexes: {
          judged_count: rows.size,
          # A post in a conversation the viewer can't read is left out of
          # the judgments (and so the count) entirely (eKmnrJ).
          offered: offered.map do |j|
            {
              id: j.to_param, name: j.reflex.name, reminder: j.reflex.reminder, score: j.score,
              message_id: j.message.obfuscated_id,
              excerpt: j.message.content.to_s.squish.truncate(140),
              created_at: j.created_at&.iso8601
            }
          end
        }
      )
    end
  end

  # The resident's reflexes, read-only: residents write and forget them
  # through conversation (docs/reflexes.md), not through this page. Forgotten
  # ones are included so their history stays visible.
  def reflexes_props
    reflexes = @agent.reflexes.order(:id).to_a
    counts = Reflex::Judgment.where(reflex_id: reflexes.map(&:id)).group(:reflex_id, :offered).count
    last_offered = Reflex::Judgment.where(reflex_id: reflexes.map(&:id), offered: true).group(:reflex_id)
      .maximum(:created_at)
    {
      enabled: ReflexCheck.enabled_for?(@agent),
      max_kept: Reflex::MAX_KEPT,
      items: reflexes.map do |reflex|
        offered = counts.fetch([ reflex.id, true ], 0)
        reflex.as_json.merge(
          release_url: reflex.held? && !reflex.discarded? && current_account.owned_by?(Current.user) ?
            account_agent_reflex_releases_path(current_account, @agent, reflex_id: reflex.to_param) : nil,
          judged_count: offered + counts.fetch([ reflex.id, false ], 0),
          offered_count: offered,
          last_offered_at: last_offered[reflex.id]&.iso8601
        )
      end
    }
  end

  # The resident's commitments (Commitment): made and managed by the
  # resident; a person who may manage one can reschedule or cancel it here.
  def commitments_props
    CommitmentPresentation.new(agent: @agent, account: current_account, viewer: Current.user, routes: helpers).as_props
  end

  # Asleep because its plan lapsed; the Billing tab is where it is paid
  # (shown only to those who can pay).
  # The Appearance tab's voice picker. The standard voices themselves come
  # from Agents::VoicesController#index after the page has drawn, so a slow
  # or absent provider never holds up the settings page.
  def voice_props
    {
      current_voice_id: @agent.voice_id,
      current_phonon_voice: @agent.phonon_voice,
      # One read-only line: how its ElevenLabs voice is read aloud, set by
      # the resident through PUT /api/v1/agent/voice/delivery.
      delivery_summary: @agent.voice_delivery.present? ? "#{@agent.speech_delivery.summary} (set by #{@agent.name})" : "house defaults",
      default_phonon_voice: PhononVoices.default.id,
      # The engine this resident speaks with now (SpeechEngine), and whether
      # the account is on ElevenLabs at all: the ElevenLabs list is shown then.
      speech_engine: SpeechEngine.for(current_account, @agent).engine,
      account_speech_engine: SpeechEngine.account_engine(current_account),
      voices_path: voices_account_agent_path(current_account, @agent),
      update_path: voice_account_agent_path(current_account, @agent),
      preview_path_template: voice_preview_account_agent_path(current_account, @agent, voice_id: "VOICE_ID")
    }
  end

  def billing_hold_props
    return nil unless @agent.billing_held?

    { billing_url: current_account.owned_by?(Current.user) ? account_billing_path(current_account) : nil }
  end

  # The Plan step, for an account that pays per resident; nil otherwise.
  def birth_billing_props
    return nil unless Billing::BirthGate.requires_plan?(current_account)
    # The phone app sells nothing (NativeApp): it learns only that a plan is
    # needed, never the sizes, prices or payment details.
    return { plan_on_web: true } if native_app?

    can_pay = current_account.owned_by?(Current.user)
    payment_method, payment_method_error = nil, false
    if can_pay && Billing.configured?
      begin
        payment_method = Billing::PaymentMethod.new(account: current_account).current&.as_json
      rescue Stripe::StripeError => error
        Rails.error.report(error, handled: true, context: { subsystem: "billing" })
        payment_method_error = true
      end
    end
    {
      can_pay: can_pay,
      test_mode: Billing.test_mode?,
      publishable_key: Billing.publishable_key,
      tiers: Billing::Tier.all.select(&:purchasable?).as_json,
      account_plans: Billing::AccountPlan.all.as_json,
      account_plan: current_account.account_plan_json,
      offers: current_account.purchasable_offers.as_json,
      payment_method: payment_method,
      payment_method_error: payment_method_error,
      contact_email: Billing.contact_email,
      card_setup_url: account_billing_card_path(current_account),
      card_setup_complete_url: complete_account_billing_card_path(current_account),
      birth_orders_url: account_birth_orders_path(current_account),
      # A new resident joins the account's live subscription (eoXAEj 2b):
      # no card terms, the quote comes after Create.
      adds_to_bill: Billing::Reconcile.applies?(current_account),
      # Whether a resident bought now at the catalogue price is the one the
      # account's plan includes (Billing::Included): it costs its size less
      # a Small.
      included_available: Billing::Included.available?(current_account)
    }
  end

  def portability_props
    can_manage = current_account.owned_by?(Current.user)
    supported = @agent.externally_hosted? && !@agent.imported_home?
    reason = Agents::Portability::Export.unavailable_reason(@agent)
    if can_manage && !reason
      begin
        Agents::Portability::Transport.new(@agent).stopped!
      rescue Agents::Portability::Error, Agents::Resources::OwnershipError
        reason = "Stop the resident before export; runtime state must be verifiable"
      end
    end
    { can_manage: can_manage, export_url: portable_export_account_agent_path(current_account, @agent),
      import_url: import_account_agents_path(current_account),
      stop_url: supported ? portability_stop_account_agent_path(current_account, @agent) : nil,
      activate_url: supported && !@agent.active? && @agent.paused? ? portability_activate_account_agent_path(current_account, @agent) : nil,
      imported: @agent.portability_custody.present?, export_ready: can_manage && reason.nil?, unavailable_reason: reason }
  end

  def set_agent
    @agent = current_account.agents.find(params[:id])
  end

  def resident_api_keys_props
    return unless current_account.owned_by?(Current.user) && @agent.hosted?

    {
      create_url: account_agent_other_body_keys_path(current_account, @agent),
      keys: ApiKey.resident_named.where(account: current_account, agent: @agent).by_creation.map do |key|
        ApiKeyPresentation.new(key).as_json.merge(revoke_url: account_agent_other_body_key_path(current_account, @agent, key))
      end
    }
  end

  def update_notice(model_changed)
    return "Resident updated" unless model_changed && @agent.identity_owned_by_agent?

    expiry = 7.days.from_now.to_date.strftime("%-d %B")
    message = "#{@agent.name} was updated. An account-wide notice will stand until #{expiry}."
    if @agent.external? && @agent.health_state == "healthy"
      "#{message} souls.house has requested a fresh orientation on the new model."
    else
      "#{message} The resident will see the notice on their next activation."
    end
  end

  def grouped_models
    Agents::ModelCatalogue.grouped
  end

  # The "I have my own keys" path on the new-resident page sends the one key
  # the chosen model needs. It is saved to the account like any other model
  # key, before the birth, so the first container already has it.
  def birth_provider_key_refused?
    key = params.fetch(:provider_key, {}).permit(:provider, :value)
    value = key[:value].to_s.strip
    return false if value.blank?

    provider = key[:provider].to_s
    error = if !Account::AI_PROVIDERS.key?(provider.to_sym)
      "Unknown model provider"
    elsif !current_account.ai_credentials_manageable_by?(Current.user)
      "Only account owners and administrators can add model API keys"
    end
    if error
      redirect_to new_account_agent_path(current_account), inertia: { errors: { base: [ error ] } }
      return true
    end

    current_account.update_ai_api_keys!(set: { provider => value })
    audit("update_agent_api_keys", current_account, provider: provider, source: "new_resident")
    false
  end

  def service_connections_for_agent
    accesses = @agent.agent_service_accesses.index_by(&:service_connection_id)
    current_account.service_connections
      .connected
      .includes(:connected_by_user)
      .map do |connection|
        access = accesses[connection.id]
        connection.as_connection_json(current_user: Current.user).merge(
          enabled: access&.enabled? || false,
          provisioning_status: access&.provisioning_status,
          access_update_url: account_agent_service_access_path(current_account, @agent, connection.public_id),
          tailnet_url: connection.provider == "tailscale" ? account_agent_tailnet_path(current_account, @agent) : nil
        )
      end
  end

  # Connections other houses share with this resident as their guest
  # (JWblqj): what was offered, by whom, with what authority, and where the
  # request stands. The home decides here; the sharing side's switch is on
  # its own Integrations page.
  def shared_connections_for_agent
    @agent.agent_service_accesses
      .includes(:home_approval_by, service_connection: %i[account connected_by_user])
      .select(&:foreign?)
      .sort_by { |access| [ access.home_approval == "pending" ? 0 : 1, access.service_connection_id ] }
      .map do |access|
        connection = access.service_connection
        {
          id: connection.public_id,
          provider: connection.provider,
          provider_name: connection.definition.name,
          identity: connection.external_identity,
          label: connection.display_label,
          status: connection.status,
          management_scope: connection.management_scope,
          shared_from: connection.account.name,
          shared_by: connection.connected_by_name,
          granted_scopes: connection.granted_scopes,
          effective_authority: connection.effective_authority,
          authority_summary: connection.credential_metadata.to_h["authority_summary"],
          authority_warnings: connection.authority_warnings,
          enabled: access.enabled?,
          can_send: access.can_send?,
          provisioning_status: access.provisioning_status,
          decision_url: account_agent_guest_access_approval_path(current_account, @agent, connection.public_id),
          history: GuestAccessApprovalEvent.where(agent_id: @agent.id, service_connection_id: connection.id)
            .includes(:actor_user).order(created_at: :desc, id: :desc).limit(10).map(&:as_json)
        }.merge(access.home_approval_json)
      end
  end

end
