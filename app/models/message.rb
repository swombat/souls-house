class Message < ApplicationRecord

  include RhythmListingActivity

  include Discard::Model
  include Broadcastable
  include ObfuscatesId
  include JsonAttributes
  include SyncAuthorizable
  include Message::Attachable
  include Message::Moderatable
  include Message::Replayable
  include Message::Progress
  include Message::Streamable
  include Message::Revisioned
  include Message::ReplyAttention
  include Message::SafeguardLabel
  include Message::TweetEmbeds
  include Message::TitleRequest
  include Message::RichUi

  belongs_to :ai_model, optional: true
  belongs_to :parent_tool_call, class_name: "ToolCall", foreign_key: :tool_call_id, optional: true
  has_many :tool_calls, dependent: :destroy
  has_many :tool_results, through: :tool_calls, source: :result

  # Preserve the historical string-based API and mass assignment.
  attribute :thinking, :string

  def thinking
    thinking_text
  end

  def thinking=(value)
    text_value = value.respond_to?(:text) ? value.text : value
    self.thinking_text = text_value
  end

  belongs_to :chat, touch: true
  belongs_to :user, optional: true
  belongs_to :agent, optional: true
  # Set when a pocket device posted this (CompanionDevice::Pocket). The user is
  # the device's owner, kept for authority and audit; the device is the author.
  belongs_to :companion_device, optional: true
  belongs_to :runtime_interaction, class_name: "AgentRuntimeInteraction", optional: true
  # #690: the live paid-fallback run a resident's unlinked post was made during.
  belongs_to :paid_fallback_interaction, class_name: "AgentRuntimeInteraction", optional: true
  has_one :account, through: :chat
  has_one :message_dispatch
  has_many :handoffs, class_name: "MessageHandoff", dependent: :delete_all
  has_many :phone_photo_requests, dependent: :nullify
  has_one :rhythm_occurrence
  has_many :message_stone_revisions, dependent: :destroy
  has_many :stone_revisions, through: :message_stone_revisions

  attr_accessor :skip_content_validation
  attr_accessor :suppress_automatic_dispatch
  # A line that records something about the room (a tag change) rather than
  # new conversation: it must not move the room up the list.
  attr_accessor :skip_chat_activity
  attr_reader :single_resident_response_triggered
  # Set by the resident API when a resident posts: the residents named in
  # recipient_agent_ids ([] for none). Tags in the content are read too. Nil
  # means this message hands off to no one (every other way a message is made).
  attr_accessor :handoff_recipient_ids

  broadcasts_to :chat

  validates :role, inclusion: { in: %w[user assistant system tool] }
  validates :content, presence: true, unless: -> { role.in?(%w[assistant tool]) || skip_content_validation }
  validate :not_duplicate_of_last_message, on: :create
  validate :submission_identity_unchanged, on: :update
  validate :author_is_in_private_chat, on: :create

  # Live per-message streams (SyncChannel) answer the chat's rule, so a
  # private chat's messages stream to nobody outside it, site admins included.
  def accessible_by?(user)
    chat.present? && chat.accessible_by?(user)
  end

  scope :sorted, -> { order(created_at: :asc) }
  # What a written transcript reads from every message: who wrote it (a
  # person's name is on their profile), whether the house has labelled it,
  # whether a rhythm opened with it, and its files.
  # Preloaded together so that a transcript costs the same number of queries
  # however long the conversation is (test/models/transcript_queries_test.rb).
  # A reader that prints something more per message adds it at the call.
  scope :for_transcript, -> {
    includes(:agent, :companion_device, :safeguard_detection, { user: :profile, rhythm_occurrence: :rhythm },
      attachments_attachments: :blob, audio_recording_attachment: :blob)
  }
  # What a resident sent itself, with its own key or from a run. The house also
  # writes lines in a resident's name ("Mira is currently unreachable", a
  # rhythm's opening), which are no sign that it was there.
  scope :posted_by_resident, -> {
    without_safeguard_label.where(role: "assistant").where.not(agent_id: nil)
      .where("messages.api_key_id IS NOT NULL OR messages.runtime_interaction_id IS NOT NULL")
  }

  # viewer: whose search this is. Private conversations they aren't in are
  # left out entirely (Chat.visible_to); without a viewer, private ones are.
  def self.search_in_account(account, query, viewer: nil)
    return none if query.blank?

    joins(:chat)
      .where(chats: { account_id: account.id, discarded_at: nil })
      .merge(viewer ? Chat.visible_to(viewer) : Chat.where(private: false))
      .where(discarded_at: nil)
      .where("messages.content ILIKE ?", "%#{sanitize_sql_like(query)}%")
      .where(role: %w[user assistant])
      .includes(:chat, :user, :agent)
      .order(created_at: :desc)
  end

  after_create :record_chat_message_time
  after_create :reopen_all_agents_for_initiation, if: :human_message_in_group_chat?
  after_create :accept_single_resident_dispatch, if: :human_message_in_group_chat?
  after_create_commit :trigger_single_resident_response, if: :human_message_in_group_chat?
  after_create_commit :advance_runtime_response_chain
  # A pocket device's open clip hears back only the reply it woke.
  after_commit :deliver_pocket_replies, on: %i[create update],
    if: -> { agent_id.present? && (previously_new_record? || saved_change_to_streaming? || saved_change_to_progress_message?) }
  after_create :accept_resident_handoffs, if: -> { !handoff_recipient_ids.nil? && role == "assistant" && agent_id }
  after_create_commit :enqueue_resident_handoffs, if: -> { @accepted_handoffs.present? }
  after_save_commit :refresh_chat_context_tokens, if: -> { role == "assistant" && saved_change_to_input_tokens? }

  def record_chat_message_time
    return if skip_chat_activity

    chat.with_lock(PendingWake::DECISION_LOCK) do
      if chat.last_message_at.nil? || created_at > chat.last_message_at
        chat.update!(last_message_at: created_at)
      end
    end
  end
  private :record_chat_message_time

  # A human message in a room with exactly one resident wakes that resident,
  # from every entry point (web, app, API, opening message). With live
  # activity on, the wake is a durable "automatic" MessageDispatch written in
  # the transaction that accepts the message, so it is the same intent a
  # mention writes: discard cancels it before claim, a lost reservation lapses
  # to expired (no recovery; ask again), and the claim rechecks authority (#94 B). Rooms with
  # more residents keep explicit mentions; PostFromHuman skips mention
  # dispatch here so one send never makes two wakes.
  def accept_single_resident_dispatch
    return if suppress_automatic_dispatch
    return unless AgentRuntimeInteraction.live_activity_enabled?

    resident = chat.sole_resident
    return unless resident && chat.respondable?
    return unless resident.eligible_for_conversation?
    unless Agents::InferenceAvailability.dispatchable?(resident)
      @expired_oauth_resident = resident if Agents::InferenceAvailability.oauth_sign_in_expired?(resident)
      return
    end
    # Busy with an earlier message, or being backed up: hold this one as a PendingWake rather
    # than dropping it, so the resident is woken once when that ends.
    return chat.queue_wakes_for_busy!([ resident ], requested_by: "a message from #{wake_requester_name}", message: self) if chat.agent_must_wait?(resident)

    @single_resident_dispatch = MessageDispatch.accept!(message: self, target_agent_ids: [ resident.id ], kind: "automatic")
  end
  private :accept_single_resident_dispatch

  # Reserve after acceptance commits, inline, so the queued activity exists
  # before the send returns. A reservation that fails here leaves the
  # dispatch pending until it expires; the send is still accepted.
  #
  # With live activity off there is no durable run to reserve, so the room
  # keeps master's direct trigger. The two paths are exclusive: a dispatch is
  # only written while live activity is on.
  def trigger_single_resident_response
    return if suppress_automatic_dispatch
    if @single_resident_dispatch
      @single_resident_dispatch.reserve!
      @single_resident_response_triggered = @single_resident_dispatch.reserved?
    elsif @expired_oauth_resident
      ProviderAuthExpiredNotice.post!(chat: chat, agent: @expired_oauth_resident)
      @single_resident_response_triggered = false
    elsif !AgentRuntimeInteraction.live_activity_enabled?
      trigger_single_resident_directly
    end
  rescue StandardError => e
    Rails.logger.warn "[Message] #{id} accepted; sole-resident wake not reserved: #{e.class}: #{e.message}"
    @single_resident_response_triggered = false
  end
  private :trigger_single_resident_response

  def trigger_single_resident_directly
    chat.with_lock(PendingWake::DECISION_LOCK) do
      return unless chat.respondable?

      resident = chat.sole_resident
      return unless resident&.eligible_for_conversation?
      unless Agents::InferenceAvailability.dispatchable?(resident)
        ProviderAuthExpiredNotice.post!(chat: chat, agent: resident) if Agents::InferenceAvailability.oauth_sign_in_expired?(resident)
        return
      end
      return if chat.agent_response_active?(resident)

      @single_resident_response_triggered = chat.trigger_agent_response!(resident,
        wake_source_kinds: WakeProvenance.for(message: self)).present?
    end
  rescue Agent::RuntimeAvailability::Unavailable
    # A resident disabled during submission must not turn a saved message into
    # a failed send. Dispatch also rechecks availability before invoking it.
    @single_resident_response_triggered = false
  end
  private :trigger_single_resident_directly

  # A resident's post that tags (or names) another resident in the room
  # carries the request to wake them, written with the message
  # (MessageHandoff), and knocked for after the commit, so it never depends on
  # the posting run surviving to make another call.
  def accept_resident_handoffs
    # A labelled safeguard script asks no one anything on the resident's behalf.
    return if safeguard_labelled?

    @accepted_handoffs = MessageHandoff.accept!(message: self, explicit_ids: handoff_recipient_ids)
  end
  private :accept_resident_handoffs

  def enqueue_resident_handoffs
    @accepted_handoffs.select(&:pending?).each { |handoff| MessageHandoffJob.perform_later(handoff) }
  rescue StandardError => e
    Rails.logger.warn "[Message] #{id} accepted; handoff enqueue failed, it will lapse: #{e.class}: #{e.message}"
  end
  private :enqueue_resident_handoffs

  # The receipts under a resident's message: one per resident it handed off to.
  def handoff_receipts
    handoff_receipts_snapshot.first
  end

  # Which state of the receipts a copy carries: the last change to any of
  # them, in microseconds. The room page keeps the newest it has seen, so a
  # page fetched or reloaded around a change never puts an older state back
  # (chat-history.svelte.js). 0 with no handoffs. Read from the same records
  # as handoff_receipts, so a copy's values and version always match.
  def handoff_receipts_version
    handoff_receipts_snapshot.last
  end

  # A targeted patch, not a refresh: the room page reloads only its recent
  # window, and a receipt under an older message already on screen must move
  # too (chat-history.svelte.js applies it to whichever window holds it).
  def broadcast_handoff_receipts
    @handoff_receipts_snapshot = nil
    handoffs.reset
    receipts, version = handoff_receipts_snapshot
    ActionCable.server.broadcast("Chat:#{chat.obfuscated_id}", {
      action: "handoff_receipts", chat_id: chat.to_param, message_id: to_param,
      handoff_receipts: receipts, handoff_receipts_version: version
    })
  end

  # One read of the handoffs serves both the receipts and their version.
  def handoff_receipts_snapshot
    @handoff_receipts_snapshot ||= if role == "assistant"
      records = handoffs.loaded? ? handoffs.sort_by(&:id) : handoffs.includes(:recipient_agent).order(:id).to_a
      latest = records.map(&:updated_at).max
      [ records.map(&:as_receipt_json), latest ? (latest.to_r * 1_000_000).to_i : 0 ]
    else
      [ [], 0 ]
    end
  end
  private :handoff_receipts_snapshot

  def advance_runtime_response_chain
    runtime_interaction&.advance_response_chain! if role == "assistant"
  end
  private :advance_runtime_response_chain

  json_attributes :role, :content, :thinking, :thinking_preview, :user_name, :user_avatar_url,
                  :progress_message, :progress_break_after, :progress_status, :progress_run_id, :runtime_interaction_id,
                  :completed, :created_at_formatted, :created_at_hour, :streaming,
                  :files_json, :stones_json, :tweet_embeds_json, :content_html, :tools_used, :tool_status,
                  :author_name, :author_type, :author_colour, :input_tokens, :output_tokens,
                  :editable, :deletable, :controls_admin_only,
                  :moderation_flagged, :moderation_severity, :moderation_scores,
                  :audio_source, :audio_url, :voice_mode,
                  :voice_available, :voice_audio_url,
                  :reasoning_skip_reason, :reasoning_skip_reason_label, :rhythm_provenance, :safeguard,
                  :runtime_model_label, :api_key_label, :paid_fallback, :handoff_receipts, :handoff_receipts_version, :notice_link,
                  :author_agent_id do |hash, options|
    if options&.dig(:include_ruby_llm_telemetry) && (telemetry = ruby_llm_telemetry)
      hash["ruby_llm_telemetry"] = telemetry
    end

    hash
  end

  def completed?
    # User messages are always completed
    # Assistant messages are completed if they have content or attachments
    role == "user" || (role == "assistant" && (content.present? || attachments.attached?))
  end

  alias_method :completed, :completed?

  # The model that actually produced a resident's answer, from the execution
  # record of its turn. It is fixed when the turn runs, so later changes to the
  # conversation's selection never relabel an earlier answer.
  def runtime_model_label
    return unless role == "assistant" && agent_id
    if (fallback = paid_fallback)
      return fallback[:model_label]
    end
    return unless runtime_interaction

    AgentRuntimeInteraction.model_label_for(runtime_interaction.model)
  end

  # An answer the resident gave on its owner's paid fallback (#690): read
  # from the attempt that was dispatched (provider house, model
  # fallback/<id>), never from the resident's current settings or anything
  # the model wrote, so the label can't drift after the fact.
  def paid_fallback
    return unless role == "assistant" && agent_id

    run = [ runtime_interaction, paid_fallback_interaction ].compact.find do |candidate|
      candidate.provider == "house" && ResidentFallback::Gateway.fallback_model?(candidate.model)
    end
    return unless run

    model_id = run.model.delete_prefix(ResidentFallback::Gateway::PREFIX)
    {
      model_label: ResidentFallback::Models.label(model_id),
      provider_label: "OpenRouter",
      payer_label: "paid by this account's OpenRouter key"
    }
  end

  def rhythm_provenance
    occurrence = rhythm_occurrence
    return unless occurrence

    {
      title: occurrence.rhythm_title, creator_name: occurrence.creator_label,
      creator_type: role == "assistant" ? "agent" : "user",
      scheduled_for: occurrence.scheduled_for.iso8601, manual: occurrence.manual,
      rhythm_url: occurrence.rhythm && Rails.application.routes.url_helpers.account_rhythm_path(chat.account, occurrence.rhythm)
    }
  end

  def stones_json
    (stone_revisions.loaded? ? stone_revisions : stone_revisions.includes(:stone)).map do |revision|
      stone = revision.stone
      {
        id: revision.to_param, title: revision.title, number: revision.number,
        url: stone.public_url(number: revision.number),
        latest_url: "/stones/#{stone.public_token}",
        newer_revision_available: stone.latest_revision.number > revision.number,
        withdrawn: stone.withdrawn?
      }
    end
  end

  def user_name
    user&.full_name
  end

  def user_avatar_url
    user&.avatar_url
  end

  # Who a held wake says sent this: a pocket device speaks as itself, never
  # as the member who owns it (Mira, JnwomB).
  def wake_requester_name
    return author_name if companion_device.present? || user.nil?

    ResidentFacingName.for(user)
  end

  def author_name
    if safeguard_labelled?
      SafeguardNoticeRenderer::HOUSE_AUTHOR_NAME
    elsif agent.present?
      agent.name
    elsif companion_device.present?
      companion_device.name
    elsif user.present?
      user.full_name.presence || user.email_address.split("@").first
    elsif role == "system"
      SafeguardNoticeRenderer::HOUSE_AUTHOR_NAME
    else
      "System"
    end
  end

  # The resident who wrote this, as the obfuscated id the frontend uses for
  # residents (agent_id in the payload is the raw column). Lets the trigger bar
  # release only the resident whose reply arrived.
  def author_agent_id
    Agent.encode_id(agent_id) if agent_id && !safeguard_labelled?
  end

  def author_type
    if safeguard_labelled?
      "system"
    elsif agent.present?
      "agent"
    elsif user.present?
      "human"
    else
      "system"
    end
  end

  def author_colour
    if safeguard_labelled?
      nil
    elsif agent.present?
      agent.colour
    elsif user.present?
      user.chat_colour
    end
  end

  def created_at_formatted
    created_at.strftime("%l:%M %p")
  end

  def created_at_hour
    created_at.strftime("%Y-%m-%d %l:00")
  end

  def content_html
    render_markdown
  end

  def thinking_preview
    return nil if thinking.blank?
    thinking.truncate(80, separator: " ")
  end

  # A labelled safeguard script is never read aloud in the resident's voice.
  def voice_available
    role == "assistant" && agent&.voiced? && !safeguard_labelled?
  end

  def ruby_llm_telemetry
    return unless role == "assistant"
    return if agent&.externally_hosted?

    token_usage = {
      input_tokens: input_tokens,
      output_tokens: output_tokens,
      cache_read_tokens: cached_tokens,
      cache_write_tokens: cache_creation_tokens
    }

    telemetry = {
      model: model_id_string.presence || chat.model_id,
      instrumentation_complete: token_usage.values.none?(&:nil?),
      **token_usage
    }

    layout = {
      prompt_layout_version: prompt_layout_version,
      stable_prompt_bytes: stable_prompt_bytes,
      transcript_prompt_bytes: transcript_prompt_bytes,
      envelope_prompt_bytes: envelope_prompt_bytes,
      stable_prompt_sha256: stable_prompt_sha256
    }
    telemetry.merge!(layout) if layout.values.any?(&:present?)
    telemetry
  end

  def content_for_speech(limit: Message::SpeechText::MAX_LENGTH)
    Message::SpeechText.new(content, limit:).to_s
  end

  def owned_by?(user)
    role == "user" && (user_id == user&.id || user&.site_admin)
  end

  alias_method :editable_by?, :owned_by?
  alias_method :deletable_by?, :owned_by?

  def editable
    owned_by_viewer?
  end

  # Edit/delete offered only because the viewer is a site admin, not the author.
  def controls_admin_only
    role == "user" && Current.user.present? && user_id != Current.user.id && Current.site_admin?
  end

  # A human edit or discard, serialized against this message's wake (#94 B,
  # step 4b-ii) under the dispatch lock, so it lands wholly before or wholly
  # after the wake is reserved or claimed. An edit cancels a wake that has not
  # been reserved and never retargets it; a discard also cancels reserved,
  # unclaimed runs.
  def update_as_author(attributes)
    with_dispatch_lock do
      updated = update(attributes)
      if updated && saved_change_to_content?
        message_dispatch&.source_edited!
        withdraw_from_held_wakes!
      end
      updated
    end
  end

  def discard_as_author!
    with_dispatch_lock do
      discard!
      message_dispatch&.source_discarded!
    end
  end

  def deletable
    owned_by_viewer?
  end

  private

  # owned_by?(Current.user), which a page asks twice of every message on it,
  # with the site-admin half answered once a request.
  def owned_by_viewer?
    role == "user" && (user_id == Current.user&.id || Current.site_admin?)
  end

  def human_message_in_group_chat?
    role == "user" && user_id.present? && chat.manual_responses?
  end

  # An edit withdraws this message from any wake still held for a busy
  # resident (PendingWake), as an edit cancels a pending dispatch: the
  # request it made is not re-read from the new text. A wake already released
  # keeps it, as a reserved dispatch does. This runs while the edit holds the
  # message row, and release locks that row before deciding, so the two are
  # serialized.
  def withdraw_from_held_wakes!
    PendingWakeSource.where(message_id: id, pending_wake_id: PendingWake.open.select(:id)).delete_all
  end

  def with_dispatch_lock(&block)
    message_dispatch ? message_dispatch.with_lock(&block) : transaction(&block)
  end

  def reopen_all_agents_for_initiation
    chat.chat_agents.closed_for_initiation.update_all(closed_for_initiation_at: nil)
  end

  def refresh_chat_context_tokens
    chat.recalculate_context_tokens!
  end

  # A retry is judged against what was first submitted (ADR 0004), so the
  # identity outlives every edit, discard and restore.
  def submission_identity_unchanged
    %w[client_message_id submission_digest].each do |attribute|
      errors.add(attribute, "cannot change once sent") if attribute_changed?(attribute)
    end
  end

  # A private chat can't be posted into from outside it, by any path: posting
  # never makes anyone a participant (eKmnrJ). System lines have no author.
  def author_is_in_private_chat
    return unless chat&.private?

    author = agent || user
    return if author.nil? || chat.visible_to?(author)

    errors.add(:base, "This conversation is private")
  end

  def not_duplicate_of_last_message
    return if content.blank? || chat.nil?

    # Only check against persisted messages (exclude any unsaved records in the association)
    # Use reorder to override any default scope ordering
    last_message = chat.messages.kept.where.not(id: nil).reorder(created_at: :desc).first
    return if last_message.nil?

    if last_message.content == content && last_message.rich_ui == rich_ui
      errors.add(:base, :duplicate_message, message: "This message was already sent")
    end
  end

  def render_markdown
    renderer = Redcarpet::Markdown.new(
      Redcarpet::Render::HTML.new(
        filter_html: true,
        safe_links_only: true,
        hard_wrap: true
      ),
      autolink: true,
      no_intra_emphasis: true,
      fenced_code_blocks: true,
      tables: true,
      strikethrough: true
    )
    renderer.render(content || "").html_safe
  end

  def deliver_pocket_replies
    CompanionDevice.deliver_pocket_replies(self)
  rescue StandardError => e
    Rails.logger.warn "[Message] #{id} pocket delivery failed: #{e.class}: #{e.message}"
  end
  private :deliver_pocket_replies

end
