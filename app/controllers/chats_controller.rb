class ChatsController < ApplicationController

  include DraftAuthorBinding
  include ChatSidebarScope

  before_action :require_matching_draft_author, only: :create
  require_feature_enabled :chats
  before_action :set_chat, except: [ :index, :create, :new, :search ]
  before_action :require_available_agents, only: [ :index, :new ]
  around_action :read_settings_once, only: [ :index, :new, :show ]

  def index
    select_room_from_params
    @chats = sidebar_chats

    render inertia: "chats/new", props: {
      chats: Chat.sidebar_json_for(@chats),
      hidden_chat_ids: sidebar_hidden_chat_ids,
      agents: available_agents(as: :list),
      account: current_account.as_json,
      show_usage_in_chat: Setting.instance.show_usage_in_chat,
      file_upload_config: file_upload_config,
      voice_mode: VoiceMode.status_for(current_account)
    }
  end

  def new
    select_room_from_params
    @chats = sidebar_chats

    render inertia: "chats/new", props: {
      chats: Chat.sidebar_json_for(@chats),
      hidden_chat_ids: sidebar_hidden_chat_ids,
      account: current_account.as_json,
      agents: available_agents(as: :list),
      show_usage_in_chat: Setting.instance.show_usage_in_chat,
      file_upload_config: file_upload_config,
      voice_mode: VoiceMode.status_for(current_account)
    }
  end

  def show
    # A conversation opens in its own room. Only a click from the All chats
    # list (which carries room=all) keeps All chats; a bare link never does.
    select_room!(params[:room] == RoomSelection::ALL ? :all : @chat.room)
    props = {
      account: current_account.as_json,
      show_usage_in_chat: Setting.instance.show_usage_in_chat,
      voice_mode: VoiceMode.status_for(current_account)
    }

    if inertia_prop_requested?(:chats)
      chats = sidebar_chats
      props[:chats] = Chat.sidebar_json_for(chats)
    end
    props[:hidden_chat_ids] = sidebar_hidden_chat_ids if inertia_prop_requested?(:hidden_chat_ids)

    if inertia_prop_requested?(:messages)
      messages = @chat.messages_page
      has_more = messages.any? && @chat.messages.kept.where("id < ?", messages.first.id).exists?
      interaction_costs = InteractionCostsByMessage.new(chat: @chat, messages: messages).call
      props[:messages] = messages.map { |message| message_json(message, interaction_costs[message.id]) }
      props[:has_more_messages] = has_more
      props[:oldest_message_id] = messages.first&.to_param
    end

    props[:runtime_interactions] = runtime_interactions_for_timeline if inertia_prop_requested?(:runtime_interactions)
    # Only the costs drawer reads this, and it was the slowest prop on an open
    # (124 ms on jMAQOj); the drawer asks for it by name when it opens.
    props[:cost_breakdown] = ChatUsageReport.new(chat: @chat).call if inertia_prop_named?(:cost_breakdown)

    props[:chat] = chat_json_with_whiteboard if inertia_prop_requested?(:chat)
    props[:models] = available_models if inertia_prop_requested?(:models)
    props[:agents] = @chat.group_chat? ? agents_json(@chat.agents, as: :list) : [] if inertia_prop_requested?(:agents)
    props[:available_agents] = available_agents(as: :list) if inertia_prop_requested?(:available_agents)
    props[:addable_agents] = addable_agents_for_chat(as: :list) if inertia_prop_requested?(:addable_agents)
    props[:file_upload_config] = file_upload_config if inertia_prop_requested?(:file_upload_config)
    props[:telegram_deep_link] = telegram_deep_link_for_chat if inertia_prop_requested?(:telegram_deep_link)

    render inertia: "chats/show", props: props
  end

  def activity
    if params[:interaction].present?
      interaction = @chat.agent_runtime_interactions.find(params[:interaction])
      render json: { runtime_interaction: interaction.as_chat_activity_json }
    else
      render json: { runtime_interactions: runtime_interactions_for_timeline }
    end
  end

  # The conversation menu's "Show commitments" (Daniel, jMaDAj): every
  # commitment a resident made in this conversation, in three lists.
  # Outstanding: scheduled, or posted with the wake still in the house's
  # custody (held, retrying, woken), soonest first. Blocked: posted, and the
  # house stopped trying to wake the resident. Finished: delivered, stopped or
  # cancelled. Anyone who can open the conversation sees them, as members of
  # this house already do on the resident's page
  # (CommitmentPresentation.visible_scope); reschedule and cancel stay on that
  # page, linked for whoever may manage. Each list is capped, and its total is
  # sent so the sheet can say when it shows only part.
  def commitments
    scope = Commitment.where(source_chat_id: @chat.id, account_id: current_account.id)
    lists = {
      outstanding: scope.where(status: "scheduled").or(scope.where(status: "activated", wake_state: Commitment::IN_CUSTODY)).order(:due_at, :id),
      blocked: scope.where(status: "activated", wake_state: "blocked").order(due_at: :desc, id: :desc),
      finished: scope.where(status: "cancelled")
        .or(scope.where(status: "activated").where("commitments.wake_state IS NULL OR commitments.wake_state NOT IN (?)", Commitment::IN_CUSTODY + [ "blocked" ]))
        .order(due_at: :desc, id: :desc)
    }
    includes = %i[agent account source_chat room activation_chat activation_message cancelled_by_user cancelled_by_agent]
    render json: lists.to_h { |name, relation|
      rows = relation.includes(*includes).limit(CommitmentPresentation::LIMIT).to_a
      [ name, { items: rows.map { |commitment| conversation_commitment_json(commitment) }, total: relation.count } ]
    }
  end

  def create
    unless available_agents_scope.exists?
      redirect_to agent_creation_path, alert: "Create a resident before starting a conversation"
      return
    end

    agents = selected_agents
    if agents.empty?
      redirect_to refused_new_chat_path, alert: "Select at least one resident"
      return
    end

    @chat = current_account.chats.create_with_message!(
      chat_create_params.merge(manual_responses: true, room: room_for_new_chat),
      message_content: params[:message],
      user: Current.user,
      files: params[:files],
      audio_signed_id: params[:audio_signed_id],
      agent_ids: agents.map(&:id)
    )
    # A normal redirect can also mean refusal. Only acknowledge a persisted chat.
    submission_id = params[:draft_submission_id]
    if submission_id.is_a?(String) && submission_id.match?(/\A[0-9a-f-]{36}\z/i)
      flash[:draft_submission_id] = submission_id
    end
    audit("create_chat", @chat, **chat_create_params.to_h)
    redirect_to chat_view_path(@chat)
  rescue ActiveRecord::RecordNotFound
    redirect_to refused_new_chat_path, alert: "Select valid residents from this account"
  rescue ActiveRecord::RecordInvalid => error
    # A form left open on a room that has since been archived, for instance.
    redirect_to refused_new_chat_path, alert: error.record.errors.full_messages.to_sentence
  end

  def update
    @chat = visible_chats.kept.find(params[:id])

    if @chat.update(chat_params)
      redirect_to chat_view_path(@chat)
    else
      redirect_back_or_to chat_view_path(@chat), alert: @chat.errors.full_messages.to_sentence
    end
  end

  def search
    @query = params[:q].to_s.strip.first(500)

    if @query.present?
      @pagy, @messages = pagy(:offset, Message.search_in_account(current_account, @query, viewer: Current.user), limit: 20)
    end

    render inertia: "chats/search", props: {
      query: @query,
      results: (@messages || []).map { |m| search_result_json(m, @query) },
      pagination: pagy_to_hash(@pagy)
    }
  end

  private

  def select_room_from_params
    select_room!(room_from_key(params[:room])) if params[:room].is_a?(String)
  end

  # A refused form reopens in the room it was sent from, not the room some
  # other tab looked at last.
  def refused_new_chat_path
    room = params[:room_id].presence || RoomSelection::MAIN if params[:room_id].is_a?(String)
    new_account_chat_path(current_account, **{ room: }.compact)
  end

  # An explicit choice from the form wins; otherwise the room being viewed.
  def room_for_new_chat
    if params.key?(:room_id)
      Room.resolve_for(current_account, params[:room_id].presence)
    else
      # Viewing an archived room: new conversations start in Main (the form says so).
      selected_room == :all || (selected_room.is_a?(Room) && selected_room.archived?) ? nil : selected_room
    end
  end

  def sidebar_chats
    base_scope = visible_chats.in_room(selected_room).includes(:visual_tag)

    if params[:show_deleted].present? && can_manage_account?
      chats = base_scope.with_discarded
    else
      chats = base_scope.kept
    end
    chats = filter_sidebar_by_tag(chats)

    if params[:show_deleted].present? && can_manage_account?
      chats.latest
    else
      # Quiet rhythm runs live on their rhythm's page (Chat::QuietRhythmRun).
      chats = chats.listed
      active_chats = chats.active.pinned_first.latest
      params[:show_archived] == "true" ? active_chats + chats.archived.latest : active_chats
    end
  end

  # Hidden conversations in this room that the list would otherwise show, so
  # the Filter menu can count the ones waiting on the viewer (the browser
  # never receives the hidden rows themselves).
  def sidebar_hidden_chat_ids
    visible_chats.in_room(selected_room).kept.listed.active.hidden_from_list.pluck(:id).map { |id| Chat.encode_id(id) }
  end

  def set_chat
    @chat = visible_chats.kept.find(params[:id])
  end

  def conversation_commitment_json(commitment)
    agent = commitment.agent
    manage_url = if !commitment.manageable_by?(Current.user)
      nil
    elsif agent.account_id == current_account.id
      edit_account_agent_path(current_account, agent, tab: "commitments")
    else
      account_agent_commitments_path(current_account, agent)
    end
    commitment.as_json.merge(
      activation_url: commitment.activation_chat && account_chat_path(commitment.account, commitment.activation_chat),
      manage_url: manage_url
    )
  end

  def chat_params
    params.fetch(:chat, {})
      .permit(:model_id, :web_access, :title)
  end

  # private can be set at creation; later, Chats::PrivaciesController (eKmnrJ).
  def chat_create_params
    params.fetch(:chat, {}).permit(:title, :private)
  end

  def available_models
    @available_models ||= Chat::MODELS
  end

  def file_upload_config
    {
      max_size: Message::MAX_FILE_SIZE
    }
  end

  def available_agents(as: nil)
    agents_json(available_agents_scope, as: as)
  end

  def available_agents_scope
    current_account.conversation_agents.eligible_for_conversation.order(:paused, :name)
  end

  def selected_agents
    selection = params[:agent_ids]
    unless selection.nil? || selection.is_a?(Array) || selection.is_a?(String)
      raise ActiveRecord::RecordNotFound
    end
    ids = Array(selection).reject(&:blank?)
    return [] if ids.empty?
    raise ActiveRecord::RecordNotFound unless ids.all? { |id| id.is_a?(String) }

    current_account.conversation_agents.eligible_for_conversation.find(Agent.decode_id(ids))
  end

  def require_available_agents
    return if available_agents_scope.exists?

    redirect_to agent_creation_path, alert: "Create a resident before starting a conversation"
  end

  def agent_creation_path
    account_agents_path(current_account, create: true)
  end

  def addable_agents_for_chat(as: nil)
    return [] unless @chat.group_chat?
    scope = current_account.conversation_agents.eligible_for_conversation.where.not(id: @chat.agent_ids)
    agents_json(scope, as: as)
  end

  # Each resident is built from rows read for the whole list: the preloads of
  # Agent.for_conversation_list, this conversation's seats, and one answer
  # about who the viewer may remove. A list costs the same number of queries
  # however many residents are on it (chat_resident_list_queries_test).
  def agents_json(agents, as: nil)
    records = agents.for_conversation_list.to_a
    guest_ids = records.filter_map { |agent| agent.id if agent.account_id != current_account.id }
    guest_invites = guest_ids.any? ? current_account.guest_memberships.where(agent_id: guest_ids).pluck(:agent_id, :invite_to_new_conversations).to_h : {}
    removable_ids = removable_agent_ids(records)
    # One page asks for the room's residents and for the addable ones, and the
    # same resident appears in both; build each one once per request.
    @agents_json_memo ||= {}

    records.map do |agent|
      @agents_json_memo[[ agent.id, as ]] ||= begin
        guest = agent.account_id != current_account.id
        agent_list_json(agent, as: as).merge(
          "guest" => guest,
          "invite_to_new_conversations" => guest ? guest_invites.fetch(agent.id, false) : true,
          "can_remove_from_chat" => @chat&.persisted? && removable_ids.include?(agent.id)
        )
      end
    end
  end

  def agent_list_json(agent, as:)
    json = as.present? ? agent.as_json(as: as) : agent.as_json
    subscription = Agents::ProviderSubscriptionPresentation.call(agent)
    json = json.merge("provider_subscription" => subscription) if subscription
    # Which model this resident will run on here next, and what it may choose.
    json = json.merge("model_selection" => Agents::ModelSelection.for(agent, chat: @chat, seats: chat_seats).as_json) if @chat&.persisted?
    json
  end

  # This conversation's seats by resident id, read once a request.
  def chat_seats
    @chat_seats ||= @chat&.persisted? ? @chat.chat_agents.index_by(&:agent_id) : {}
  end

  # Only a seated resident can be removed, and who may remove one is
  # Chat#participants_removable_by.
  def removable_agent_ids(agents)
    seated = agents.select { |agent| chat_seats.key?(agent.id) }
    return Set.new if seated.empty?

    @chat.participants_removable_by(seated, Current.user).to_set(&:id)
  end

  def read_settings_once(&)
    Setting.read_once(&)
  end

  def runtime_interactions_for_timeline
    @chat.activity_timeline.map { |interaction| interaction.as_chat_activity_json(events: :ongoing) }
  end

  def message_json(message, interaction_cost = nil)
    message.as_json(include_ruby_llm_telemetry: Current.site_admin?).tap do |json|
      json["interaction_cost"] = interaction_cost if interaction_cost
    end
  end

  def chat_json_with_whiteboard
    json = @chat.as_json
    json["next_commitment"] = Chat.waiting_commitments_for([ @chat ])[@chat.id]
    json["handoff_stuck"] = Chat.handoff_stuck_ids_for([ @chat ]).include?(@chat.id)
    json["run_error_residents"] = Chat.run_error_residents_for([ @chat ])[@chat.id] || []
    json["can_make_private"] = @chat.can_make_private?(Current.user)
    json["make_private_keeps_you"] = @chat.written_by?(Current.user)
    if @chat.active_whiteboard && !@chat.active_whiteboard.deleted?
      json["active_whiteboard"] = {
        id: @chat.active_whiteboard.id,
        name: @chat.active_whiteboard.name,
        content: @chat.active_whiteboard.content,
        revision: @chat.active_whiteboard.revision,
        last_edited_at: @chat.active_whiteboard.last_edited_label,
        editor_name: @chat.active_whiteboard.editor_name
      }
    end
    json
  end

  def telegram_deep_link_for_chat
    # Only a resident's home-account members can subscribe to its bot, so a
    # guest resident's bot is not offered to people who only share the room.
    telegram_agent = @chat.agents.detect { |agent| agent.telegram_configured? && agent.account.users.exists?(Current.user.id) }
    return nil unless telegram_agent

    existing_sub = telegram_agent.telegram_subscriptions.find_by(user: Current.user, blocked: false)
    return nil if existing_sub

    telegram_agent.telegram_deep_link_for(Current.user)
  end

  def can_manage_account?
    current_account.manageable_by?(Current.user)
  end

  def inertia_partial_request?
    request.headers["X-Inertia-Partial-Component"].present?
  end

  def inertia_partial_props
    @inertia_partial_props ||= (request.headers["X-Inertia-Partial-Data"] || "").split(",").map(&:strip)
  end

  def inertia_prop_named?(prop)
    inertia_partial_request? && inertia_partial_props.include?(prop.to_s)
  end

  def inertia_prop_requested?(prop)
    return true unless inertia_partial_request?
    return true if inertia_partial_props.empty?

    inertia_partial_props.include?(prop.to_s)
  end

  def search_result_json(message, query)
    {
      id: message.to_param,
      chat_id: message.chat.to_param,
      chat_title: message.chat.title_or_default,
      room_name: message.chat.room&.name,
      snippet: snippet_around(message.content, query),
      author_name: message.author_name,
      role: message.role,
      created_at: message.created_at.strftime("%b %-d, %Y at %-l:%M %p")
    }
  end

  def snippet_around(content, query)
    return content.to_s.truncate(200) if content.blank? || query.blank?

    lines = content.lines
    match_index = lines.index { |line| line.downcase.include?(query.downcase) }
    return content.truncate(200) unless match_index

    start = [ match_index - 1, 0 ].max
    finish = [ match_index + 1, lines.length - 1 ].min
    lines[start..finish].map(&:strip).join("\n").truncate(300)
  end

end
