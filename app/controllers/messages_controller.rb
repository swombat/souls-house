class MessagesController < ApplicationController

  require_feature_enabled :chats
  include DraftAuthorBinding
  include RespondableChat
  before_action :require_matching_draft_author, only: :create
  before_action :set_chat, only: [ :index, :create ]
  before_action :set_message, only: [ :update, :destroy ]
  before_action :require_respondable_chat, only: :create
  before_action :authorize_message_modification, only: [ :update, :destroy ]

  # RECEIPTS_LIMIT bounds the catch-up a room page asks for after its cable
  # reconnects: the receipts of older messages it already shows, which a
  # reload of the recent window never reaches.
  RECEIPTS_LIMIT = 50

  def index
    return render json: { receipts: handoff_receipts_for(params[:receipts_for]) } if params.key?(:receipts_for)

    @messages = @chat.messages_page(before_id: params[:before_id])
    @has_more = @messages.any? && @chat.messages.kept.where("id < ?", @messages.first.id).exists?
    interaction_costs = InteractionCostsByMessage.new(chat: @chat, messages: @messages).call

    render json: {
      messages: @messages.map { |message| message_json(message, interaction_costs[message.id]) },
      has_more: @has_more,
      oldest_id: @messages.first&.to_param
    }
  end

  def create
    draft = if params.key?(:draft_revision)
      # Drafts never use the account administrator's widened browsing authority.
      Current.user.confirmed_accounts.find(@chat.account_id)
      ConversationDraft.for(chat: @chat, user: Current.user)
    end

    # A voice-mode turn carries one submission identity for its whole life
    # (#797): a retry whose first POST committed but lost its response gets
    # that first message back, even when a resident has replied since and the
    # repeat-of-the-last-message guard no longer sees it. Same column and
    # unique index as the app API's client_message_id.
    client_message_id = params[:client_message_id].to_s.presence
    client_message_id = nil unless client_message_id&.match?(Api::App::V1::MessagesController::CLIENT_MESSAGE_ID_FORMAT)
    if client_message_id && (existing = find_submission(client_message_id))
      return render_existing_submission(existing)
    end

    # One acceptance transaction: the message, its audit, the draft's clear and
    # any wake. A stale draft raises Conflict before anything is written.
    result = Messages::PostFromHuman.new(
      chat: @chat,
      user: Current.user,
      content: message_params[:content],
      files: params[:files],
      audio_signed_id: params[:audio_signed_id],
      voice_mode: ActiveModel::Type::Boolean.new.cast(params[:voice_mode]) || false,
      client_message_id: client_message_id,
      draft: draft,
      draft_revision: params[:draft_revision],
      consume_own_duplicate: true
    ).call(on_persisted: ->(message) { audit("create_message", message, **message_params.to_h) })
    @message = result.message

    if result.created?
      respond_to do |format|
        format.html { redirect_to account_chat_path(@chat.account, @chat) }
        format.json { render json: @message.as_json.merge(draft ? { draft: draft.as_json } : {}), status: :created }
      end
    elsif result.dispatch_unavailable?
      # Nothing was saved: a send that mentions residents needs a durable wake,
      # and there is none to reserve while live activity is off (#94 B, 4b-ii).
      notice = "Residents can't be woken right now, so your message was not sent. Please try again shortly."
      respond_to do |format|
        format.html { redirect_back_or_to account_chat_path(@chat.account, @chat), alert: notice }
        format.json { render json: { errors: [ notice ], retryable: true }, status: :service_unavailable }
      end
    elsif result.voice_mode_unavailable?
      # Nothing was saved: the mode is off for this account (or has no
      # transcription key), whatever the page that sent this believed.
      notice = "Voice mode is not available in this account, so your message was not sent."
      respond_to do |format|
        format.html { redirect_back_or_to account_chat_path(@chat.account, @chat), alert: notice }
        format.json { render json: { errors: [ notice ], voice_mode: VoiceMode.status_for(@chat.account) }, status: :forbidden }
      end
    elsif result.duplicate?
      # Duplicate message - just refresh the page silently
      respond_to do |format|
        format.html { redirect_to account_chat_path(@chat.account, @chat) }
        format.json do
          payload = result.message.persisted? ? result.message.as_json.merge(duplicate: true) : { duplicate: true }
          payload[:draft] = draft.as_json if draft && result.draft_consumed?
          render json: payload, status: :ok
        end
      end
    else
      respond_to do |format|
        format.html { redirect_back_or_to account_chat_path(@chat.account, @chat), alert: "Failed to send message: #{@message.errors.full_messages.join(', ')}" }
        format.json { render json: { errors: @message.errors.full_messages }, status: :unprocessable_entity }
      end
    end
  rescue ActiveRecord::RecordNotUnique
    # A concurrent twin with the same identity committed first.
    existing = client_message_id && find_submission(client_message_id)
    raise unless existing

    render_existing_submission(existing)
  rescue ConversationDraft::Conflict => e
    render json: { errors: [ e.message ], draft: e.draft.as_json }, status: :conflict
  rescue StandardError => e
    error "Message creation failed: #{e.message}"
    error e.backtrace.join("\n")
    respond_to do |format|
      format.html { redirect_back_or_to account_chat_path(@chat.account, @chat), alert: "Failed to send message: #{e.message}" }
      format.json { render json: { errors: [ e.message ] }, status: :unprocessable_entity }
    end
  end

  def update
    old_content = @message.content
    if @message.update_as_author(message_params)
      audit(:update_message, @message, old_content: old_content, new_content: @message.content)
      head :ok
    else
      render json: { errors: @message.errors.full_messages }, status: :unprocessable_entity
    end
  end

  # Delete is discard (#92): the row and its content stay, hidden from every
  # transcript and restorable by an admin. Repeating it is a no-op.
  def destroy
    unless @message.discarded?
      audit(:delete_message, @message, content: @message.content)
      @message.discard_as_author!
    end
    head :ok
  end

  private

  def set_chat
    @chat = visible_chats.kept.find(params[:chat_id])
  end

  def set_message
    # Only delete may find an already-discarded message, so a repeat is a no-op.
    @message = (action_name == "destroy" ? Message : Message.kept).find(params[:id])
    chats = action_name == "destroy" ? Chat.all : Chat.kept
    @chat = if Current.user.site_admin
      chats.visible_to(Current.user).find(@message.chat_id)
    else
      chats.visible_to(Current.user).where(id: @message.chat_id, account_id: Current.user.confirmed_account_ids).first!
    end
  end

  def message_params
    params.require(:message).permit(:content)
  end

  def find_submission(client_message_id)
    Message.uncached { @chat.messages.find_by(user: Current.user, client_message_id: client_message_id) }
  end

  def render_existing_submission(message)
    respond_to do |format|
      format.html { redirect_to account_chat_path(@chat.account, @chat) }
      format.json { render json: message.as_json.merge(duplicate: true), status: :ok }
    end
  end

  def handoff_receipts_for(ids)
    ids = ids.to_s.split(",").map(&:strip).reject(&:blank?).first(RECEIPTS_LIMIT)
    decoded = ids.filter_map do |id|
      Message.decode_id(id)
    rescue Hashids::InputError
      nil
    end
    messages = @chat.messages.kept.where(id: decoded, role: "assistant")
      .includes(handoffs: :recipient_agent)
    messages.to_h do |message|
      [ message.to_param, { handoff_receipts: message.handoff_receipts, handoff_receipts_version: message.handoff_receipts_version } ]
    end
  end

  def message_json(message, interaction_cost = nil)
    message.as_json(include_ruby_llm_telemetry: Current.user&.site_admin).tap do |json|
      json["interaction_cost"] = interaction_cost if interaction_cost
    end
  end

  def authorize_message_modification
    head :forbidden unless @message.owned_by?(Current.user)
  end

end
