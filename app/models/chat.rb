class Chat < ApplicationRecord

  include Discard::Model
  include Broadcastable
  include ObfuscatesId
  include SyncAuthorizable
  include JsonAttributes
  include Chat::Archivable
  include Chat::Forkable
  include Chat::AgentAssignable
  include Chat::Initiable
  include Chat::QuietRhythmRun
  include Chat::ParticipantRemoval

  belongs_to :ai_model, optional: true
  has_many :messages, -> { order(created_at: :asc) }, dependent: :destroy
  has_many :stones, dependent: :destroy
  has_many :conversation_drafts, dependent: :destroy
  include Chat::ModelSelection
  include Chat::Summarizable

  belongs_to :account
  belongs_to :visual_tag, optional: true
  validate :visual_tag_belongs_to_account
  # No room means Main (see Room).
  belongs_to :room, optional: true
  validate :room_belongs_to_account
  validate :room_is_not_archived, if: :will_save_change_to_room_id?
  belongs_to :active_whiteboard, class_name: "Whiteboard", optional: true

  has_many :chat_agents, dependent: :destroy
  has_many :agents, through: :chat_agents
  has_many :chat_participants, dependent: :delete_all
  has_many :agent_runtime_interactions, dependent: :nullify
  has_many :phone_photo_requests, dependent: :delete_all
  has_many :closed_conversation_slips, dependent: :delete_all
  validates :agents, length: { minimum: 1, message: "must include at least one resident" },
    if: -> { new_record? && manual_responses? }
  # Public creation helpers cannot start bare-model conversations. Historical
  # rows remain readable and editable through ordinary persistence.
  validates :manual_responses, inclusion: { in: [ true ], message: "must be enabled for new resident conversations" }, on: :conversation_creation

  json_attributes :title_or_default, :model_id, :model_label, :ai_model_name, :updated_at_formatted,
                  :updated_at_short, :activity_at, :message_count, :context_tokens, :cost_tokens, :reasoning_tokens, :web_access, :manual_responses,
                  :participants_json, :archived_at, :discarded_at, :archived, :discarded, :respondable, :summary do |hash, options|
    hash["visual_tag"] = visual_tag&.as_json
    hash.delete("visual_tag_id")
    hash["room_id"] = room_id && Room.encode_id(room_id)
    # For sidebar format, only include attributes used by the chat list UI.
    if options&.dig(:as) == :sidebar_json
      hash.slice!(
        "id",
        "title",
        "title_or_default",
        "updated_at",
        "updated_at_short",
        "activity_at",
        "message_count",
        "context_tokens",
        "manual_responses",
        "participants_json",
        "visual_tag",
        "room_id",
        "archived",
        "discarded",
        "private"
      )
    end
    hash
  end

  def self.json_attrs_for(options = nil)
    return json_attrs unless options&.dig(:as) == :sidebar_json

    json_attrs - [
      :model_id,
      :model_label,
      :ai_model_name,
      :updated_at_formatted,
      :cost_tokens,
      :reasoning_tokens,
      :web_access,
      :archived_at,
      :discarded_at,
      :respondable,
      :summary
    ]
  end

  broadcasts_to :account

  before_destroy :capture_rhythm_activity_account, prepend: true
  after_update :refresh_rhythm_metadata, if: -> { saved_change_to_title? || saved_change_to_discarded_at? }
  after_destroy_commit -> { RhythmActivity.broadcast_for(@rhythm_activity_account) }

  def capture_rhythm_activity_account
    @rhythm_activity_account = account if rhythm_run?
  end

  def refresh_rhythm_metadata
    return unless rhythm_run?

    activity_account = account
    ActiveRecord.after_all_transactions_commit { RhythmActivity.broadcast_for(activity_account) }
  end

  # Historical model references and string-only selections are both supported.
  validate :model_must_be_present

  # Preserve model labels on historical and harness conversations.
  after_initialize :configure_defaults

  # The title is asked for when the first person's message lands
  # (Message::TitleRequest), not here: a chat can be born empty.
  # A room move changes which room's "waiting on you" count a flag belongs to.
  # A tag change can hide it from (or bring it back to) the badge totals.
  after_update_commit :refresh_reply_attention, if: -> {
    saved_change_to_discarded_at? || saved_change_to_room_id? || saved_change_to_archived_at? || saved_change_to_visual_tag_id?
  }
  # ...and which room a working resident's spinner turns in. A rhythm run's
  # update may also be a listing change (a person's reply, or one discarded,
  # touches it; Chat::QuietRhythmRun), and only listed conversations spin.
  # Making it private takes it out of the counts everyone sees.
  after_update_commit :refresh_room_activity, if: -> {
    saved_change_to_discarded_at? || saved_change_to_room_id? || saved_change_to_private? || rhythm_run?
  }

  # nil is Main; :all is every room.
  scope :in_room, ->(room) { room == :all ? all : where(room_id: room&.id) }
  scope :latest, -> { order(Arel.sql("COALESCE(chats.last_message_at, chats.created_at) DESC"), id: :desc) }
  # Conversations whose tag keeps them on top (the Pin, or any tag set to)
  # lead; chain before `latest` so each group keeps recency order.
  scope :pinned_first, -> {
    left_joins(:visual_tag).order(Arel.sql("(visual_tags.pinned OR visual_tags.pins_to_top) IS TRUE DESC"))
  }
  # Conversations whose tag hides them from the sidebar stay out of it
  # (they are not archived; taking the tag off brings them back).
  scope :not_hidden_from_list, -> {
    left_joins(:visual_tag).where(visual_tags: { hides_from_list: [ false, nil ] })
  }
  scope :hidden_from_list, -> { joins(:visual_tag).where(visual_tags: { hides_from_list: true }) }
  # The native app's authority (issue #94): current confirmed membership of an
  # enabled account, with no site-admin widening. HTTP and cable share it.
  scope :app_accessible_to, ->(user) { kept.where(account_id: user.confirmed_accounts.select(:id)).visible_to(user) }

  # Private conversations (eKmnrJ). The one audience rule every read path
  # uses, on top of whatever account access it already checks: a chat that
  # isn't private is visible as before; a private one only to a human who
  # created or posted in it (chat_participants) or a resident seated in it.
  # No account-admin or site-admin widening. Anything else sees nothing.
  scope :visible_to, ->(actor) {
    case actor
    when User
      where("chats.private = FALSE OR chats.id IN (SELECT chat_id FROM chat_participants WHERE user_id = ?)", actor.id)
    when Agent
      where("chats.private = FALSE OR chats.id IN (SELECT chat_id FROM chat_agents WHERE agent_id = ?)", actor.id)
    else
      none
    end
  }

  # The row ID behind a public one, or nil. Only an ID that encodes back to
  # itself counts, so any other word (or another model's ID) finds nothing.
  def self.id_from_public_id(public_id)
    id = hashids.decode(public_id).first
    id if id.is_a?(Integer) && encode_id(id) == public_id
  rescue Hashids::InputError
    nil
  end

  # For counts with no particular viewer: private conversations never count.
  scope :visible_to_or_unprivate, ->(viewer) { viewer ? visible_to(viewer) : where(private: false) }

  # True while the conversation's first residents are being seated (creation
  # and forks); a private chat refuses any seat after that (ChatAgent).
  attr_accessor :opening_seats

  # Made private after it started (eKmnrJ, Daniel: "you decide who's in and
  # then you declare that no one else can see it"). Who's in is who is there
  # now: the residents seated, the person doing it, and every human who has
  # written in it. Everyone else loses it from list, search and link. One way.
  # Only someone who has written in it can close it (#1092): a reader who never
  # wrote can't shut the other readers out. (A starter isn't recorded, and a
  # conversation a resident started has none.)
  # Who may press it (Daniel, eKmnrJ): anyone who has written in it, or a site
  # admin or an admin of the account. An admin who hasn't written closes it to
  # the writers and the residents and loses it themselves.
  def can_make_private?(user)
    !private? && user.present? && (written_by?(user) || private_lock_admin?(user))
  end

  def written_by?(user)
    user.present? && Message.where(chat_id: id, user_id: user.id).exists?
  end

  def private_lock_admin?(user)
    user.site_admin || account.memberships.confirmed.find_by(user_id: user.id)&.admin? || false
  end

  def make_private!(by:)
    # The account lock first, as Stone#revise! takes it, so a publication in
    # flight and this conversion are serialized and each sees the other (#1092).
    account.with_lock do
      lock!
      return false if private?
      raise NotAWriter, "Only someone who has written in this conversation, or an admin, can make it private" unless can_make_private?(by)
      # Every stone is a public page; a private conversation can't have one up.
      raise PublishedStones, "Withdraw this conversation's published stones first" if stones.available.exists?

      update!(private: true)
      now = Time.current
      writer_ids = Message.where(chat_id: id).where.not(user_id: nil).distinct.pluck(:user_id)
      # An admin who hasn't written isn't kept: they close it and lose it.
      rows = writer_ids.map do |user_id|
        { chat_id: id, user_id: user_id, source: user_id == by.id ? "made_private" : "writer", created_at: now }
      end
      ChatParticipant.insert_all(rows, unique_by: %i[chat_id user_id]) if rows.any?
      true
    end
  end

  def visible_to?(actor)
    return true unless private?

    case actor
    when User then chat_participants.exists?(user_id: actor.id)
    when Agent then chat_agents.exists?(agent_id: actor.id)
    else false
    end
  end

  # Raised where a private chat is asked for by someone outside it; callers
  # answer as if it didn't exist (404), never with a 403 that confirms it.
  class NotVisible < StandardError; end
  class PublishedStones < StandardError; end
  class NotAWriter < StandardError; end

  def ensure_visible_to!(actor)
    raise NotVisible unless visible_to?(actor)
  end

  # SyncAuthorizable's check, with the private rule first: a site admin's
  # widening doesn't reach a private chat (live sync subscriptions use this).
  def accessible_by?(user)
    return false unless user
    # Confirmed membership, never Account#accessible_by?'s site-admin widening.
    return visible_to?(user) && account.memberships.confirmed.exists?(user: user) if private?
    return true if user.site_admin

    account.accessible_by?(user)
  end

  def activity_at
    last_message_at || created_at
  end

  def refresh_room_activity
    RoomActivity.refresh_for(account) if agent_runtime_interactions.working.exists?
  end

  def refresh_reply_attention
    ReplyExpectation.joins(:message).where(messages: { chat_id: id }).distinct.pluck(:user_id)
      .each { |uid| ReplyExpectation.refresh_for(uid) }
  end

  # Create chat with optional initial message
  # The opening message wakes residents the same way a later send does: a
  # room with one resident wakes it automatically (Message), and a room with
  # several wakes the residents the message @mentions, through the same
  # durable mention dispatch PostFromHuman writes. The dispatch is accepted in
  # this transaction and enqueued once every enclosing transaction commits.
  # While live activity is off there is no durable run to reserve, so the
  # conversation is still created and the mention simply doesn't wake anyone
  # (the person can ask again from the room).
  def self.create_with_message!(attributes, message_content: nil, user: nil, files: nil, agent_ids: nil, audio_signed_id: nil, automatic_response: true)
    transaction do
      chat = new(attributes)
      chat.opening_seats = true
      chat.agent_ids = agent_ids if agent_ids.present?
      chat.save!(context: :conversation_creation)
      chat.opening_seats = false
      ChatParticipant.record!(chat: chat, user: user, source: "creator")

      if message_content.present? || (files.present? && files.any?)
        message = chat.messages.create!({
          content: message_content || "",
          role: "user",
          user: user,
          suppress_automatic_dispatch: !automatic_response,
          skip_content_validation: message_content.blank? && files.present? && files.any? # Skip content validation if we have files but no content
        })
        message.attachments.attach(files) if files.present? && files.any?
        if audio_signed_id.present?
          # Locked until commit, as in Messages::PostFromHuman: a recording
          # discarded or swept first leaves the opening message its text.
          if (audio = VoiceNote.lock_for_send(audio_signed_id))
            message.audio_recording.attach(audio)
            message.update!(audio_source: true)
          else
            Rails.logger.warn "Invalid or removed audio_signed_id for initial message in chat #{chat.id}"
          end
        end
        chat.send(:accept_opening_mention_dispatch, message) if automatic_response
      end
      chat
    end
  end

  def accept_opening_mention_dispatch(message)
    return if sole_resident
    return unless AgentRuntimeInteraction.live_activity_enabled?

    # Nobody is responding in a new conversation yet, but one can be mid-backup.
    queue_wakes_for_busy!(busy_mentioned_agents(message.content.to_s), requested_by: "a mention from #{message.author_name}", message: message)
    target_ids = mentioned_agent_ids(message.content.to_s)
    return if target_ids.empty?

    dispatch = MessageDispatch.accept!(message: message, target_agent_ids: target_ids)
    ActiveRecord.after_all_transactions_commit do
      MessageDispatchJob.perform_later(dispatch)
    rescue StandardError => e
      Rails.logger.warn "[Chat] opening dispatch #{dispatch.id} enqueue failed, wake will lapse: #{e.class}: #{e.message}"
    end
  end
  private :accept_opening_mention_dispatch

  def title_or_default
    title.presence || "New Conversation"
  end

  # Returns cached JSON representation, invalidated when chat is updated
  # (which happens automatically when messages are added via touch: true)
  def cached_json(as: nil)
    Rails.cache.fetch(json_cache_key(as: as)) do
      as.present? ? as_json(as: as) : as_json
    end
  end

  def cached_sidebar_json
    cached_json(as: :sidebar_json)
  end

  def self.cached_json_for(chats, as: nil)
    return [] if chats.blank?

    entries = chats.map { |chat| [ chat, chat.json_cache_key(as: as) ] }
    cached = Rails.cache.read_multi(*entries.map(&:last))
    missing = {}

    entries.each do |chat, key|
      next if cached.key?(key)

      missing[key] = as.present? ? chat.as_json(as: as) : chat.as_json
    end

    if missing.any?
      if Rails.cache.respond_to?(:write_multi)
        Rails.cache.write_multi(missing)
      else
        missing.each { |key, value| Rails.cache.write(key, value) }
      end
    end

    entries.map { |_, key| cached[key] || missing[key] }
  end

  # Run state must not be cached with chat content or touch/reorder the chat.
  # Nor must a waiting commitment: it changes without the chat changing.
  def self.sidebar_json_for(chats)
    chats = chats.to_a
    active_runs = AgentRuntimeInteraction.working
      .where(chat_id: chats.map(&:id))
      .pluck(:chat_id, :agent_id, Arel.sql(AgentRuntimeInteraction.waking_phase_sql))
    working = Hash.new { |hash, key| hash[key] = [] }
    waking = Hash.new { |hash, key| hash[key] = {} }
    active_runs.each do |chat_id, agent_id, is_waking|
      working[chat_id] << agent_id unless working[chat_id].include?(agent_id)
      waking[chat_id][agent_id] = waking[chat_id].fetch(agent_id, true) && is_waking
    end
    waiting = waiting_commitments_for(chats)
    stuck = handoff_stuck_ids_for(chats)
    errored = run_error_residents_for(chats)

    cached_json_for(chats, as: :sidebar_json).zip(chats).map do |json, chat|
      ids = working[chat.id].map { |id| Agent.encode_id(id) }
      waking_ids = waking[chat.id].filter_map { |id, all_waking| Agent.encode_id(id) if all_waking }
      json.merge("working_agent_ids" => ids, "waking_agent_ids" => waking_ids,
                 "next_commitment" => waiting[chat.id],
                 "handoff_stuck" => stuck.include?(chat.id),
                 "run_error_residents" => errored[chat.id] || [])
    end
  end

  # Residents whose latest run in a conversation ended in an error (Daniel,
  # 13 Nov, jgDWoJ): the sidebar shows a red circled exclamation mark in the
  # commitment clock's place, winning over the clock and the stuck hand. Only
  # residents still in the room count, and only each one's newest run there,
  # so a run that goes cleanly (or a new one starting) clears it. "Error" is
  # what the room's run card already says: a live run whose execution state is
  # failed or timed_out; an older run that finished with an error message, an
  # HTTP failure or a non-zero exit (chat_activity_status "failed").
  # One query for the list: { chat_id => [names] }.
  RUN_ERROR_STATES = %w[failed timed_out].freeze

  def self.run_error_residents_for(chats)
    ids = chats.map(&:id)
    return {} if ids.empty?

    latest = AgentRuntimeInteraction
      .joins("INNER JOIN chat_agents ON chat_agents.chat_id = agent_runtime_interactions.chat_id " \
             "AND chat_agents.agent_id = agent_runtime_interactions.agent_id")
      .where(chat_id: ids)
      .select("DISTINCT ON (agent_runtime_interactions.chat_id, agent_runtime_interactions.agent_id) " \
              "agent_runtime_interactions.*")
      .order("agent_runtime_interactions.chat_id, agent_runtime_interactions.agent_id, agent_runtime_interactions.id DESC")

    rows = AgentRuntimeInteraction.from(latest, :agent_runtime_interactions)
      .joins(:agent)
      .where(<<~SQL.squish, RUN_ERROR_STATES)
        agent_runtime_interactions.execution_state IN (?)
        OR (agent_runtime_interactions.execution_state IS NULL
            AND agent_runtime_interactions.finished_at IS NOT NULL
            AND (COALESCE(agent_runtime_interactions.error_message, '') <> ''
                 OR COALESCE(agent_runtime_interactions.transport_status, 0) >= 400
                 OR COALESCE(agent_runtime_interactions.runtime_returncode, 0) <> 0))
      SQL
      .order("agents.name")
      .pluck("agent_runtime_interactions.chat_id", "agents.name")

    rows.group_by(&:first).transform_values { |list| list.map(&:last) }
  end

  # A conversation stuck at the resident handoff limit (Daniel, 11 Nov,
  # jaMvBj): since the last message from a person, a resident's request to
  # another resident was refused as loop_cap and no later run has read it.
  # Nothing in the room moves until someone posts, so the sidebar shows a red
  # hand in the commitment clock's place. Clears when a person posts (the
  # count restarts) or the refused request is delivered after all. Read as
  # MessageHandoff.since_last_human_message reads it. One query for the list.
  def self.handoff_stuck_ids_for(chats)
    ids = chats.map(&:id)
    return Set.new if ids.empty?

    MessageHandoff
      .where(chat_id: ids, status: "blocked", reason: MessageHandoff::LOOP_CAP_REASON)
      .where(<<~SQL.squish)
        message_handoffs.message_id > COALESCE((
          SELECT MAX(human.id) FROM messages human
          WHERE human.chat_id = message_handoffs.chat_id
            AND human.role = 'user' AND human.user_id IS NOT NULL
        ), 0)
      SQL
      .distinct.pluck(:chat_id).to_set
  end

  # A resident's scheduled promise to come back to this conversation
  # (Daniel, 7 Nov, JdwZaj JnwgVy): the sidebar marks the thread so that
  # scrolling the list shows where something will wake. Only commitments
  # due in the conversation they were made in count; one that opens a new
  # conversation wakes nothing here. The earliest one is named, with how
  # many are waiting. One query for the whole list.
  def self.waiting_commitments_for(chats)
    rows = Commitment.scheduled
      .where(destination: "same_conversation", source_chat_id: chats.map(&:id))
      .joins(:agent)
      .order(:due_at, :id)
      .pluck(:source_chat_id, :due_at, "agents.name")

    rows.group_by(&:first).transform_values do |list|
      _, due_at, name = list.first
      { "due_at" => due_at.iso8601, "resident_name" => name, "count" => list.size }
    end
  end

  def json_cache_key(as: nil)
    "#{cache_key_with_version}/json/#{as || 'default'}/v4/#{visual_tag&.cache_key_with_version || 'untagged'}"
  end

  def updated_at_formatted
    updated_at.strftime("%b %d at %l:%M %p")
  end

  def updated_at_short
    updated_at.strftime("%b %d")
  end

  def message_count
    messages.kept.count
  end

  # Returns paginated messages for display
  # Uses cursor-based pagination with before_id for efficient loading of older messages
  # Returns the most recent N messages that are older than before_id, in ascending order for display
  #
  # The page shows more of each message than a transcript does (the speaker's
  # avatar, the run, stones, handoffs, embeds, voice), so it adds those to
  # Message.for_transcript. A page costs the same number of queries however
  # many messages and speakers are on it
  # (test/controllers/chat_message_list_queries_test.rb); what a message prints
  # from another table belongs in one of these two lists.
  def messages_page(before_id: nil, limit: 30)
    scope = messages.kept.for_transcript
      .includes(:runtime_interaction, :paid_fallback_interaction, { user: { profile: { avatar_attachment: :blob } } },
        stone_revisions: :stone, handoffs: :recipient_agent, message_tweet_embeds: :tweet_embed)
      .with_attached_attachments.with_attached_audio_recording.with_attached_voice_audio
    scope = scope.where("messages.id < ?", Message.decode_id(before_id)) if before_id.present?
    # Use reorder to replace the association ordering,
    # get the most recent messages by ordering by ID DESC, limit, then reverse for display
    scope.reorder(id: :desc).limit(limit).reverse
  end

  # Worst-case input-token pressure across recent assistant turns. Cached on the row so the chats
  # sidebar can include it without N+1 queries; refreshed by Message after_save_commit.
  def recalculate_context_tokens!
    # pluck, not maximum: Rails applies a limit to the one row MAX returns, not to the rows it reads.
    value = messages.kept.where(role: "assistant").reorder(created_at: :desc).limit(10).pluck(:input_tokens).compact.max || 0
    return if value == context_tokens
    update_columns(context_tokens: value, updated_at: Time.current)
  end

  # Lifetime billed input/output tokens for this chat.
  def cost_tokens
    {
      input:  messages.sum(:input_tokens),
      output: messages.sum(:output_tokens)
    }
  end

  # Lifetime reasoning tokens for this chat.
  def reasoning_tokens
    messages.sum(:thinking_tokens)
  end

  # Returns participants info for group chats (agents + unique humans)
  def participants_json
    return [] unless manual_responses?

    residents = agents.with_attached_avatar.map do |agent|
      { type: "agent", id: agent.to_param, name: agent.name, icon: agent.icon, colour: agent.colour, avatar_url: agent.avatar_url }
    end
    people = people_who_wrote.map do |user|
      {
        type: "human", name: user.full_name.presence || user.email_address.split("@").first,
        avatar_url: user.avatar_url, colour: user.chat_colour
      }
    end
    residents + people
  end

  # The people with a message here, in the order the database gives them,
  # each with their profile and avatar read together and not a person at a
  # time (test/controllers/chat_message_list_queries_test.rb).
  def people_who_wrote
    user_ids = messages.kept.unscope(:order).where.not(user_id: nil).distinct.pluck(:user_id)
    User.where(id: user_ids).includes(profile: { avatar_attachment: :blob }).index_by(&:id).values_at(*user_ids)
  end

  # Group chat functionality
  def group_chat?
    manual_responses?
  end

  # An ArgumentError, so the web still treats it as a refused trigger; the app
  # API tells it apart as a 409 (#94 B, step 4b-iii).
  class AlreadyResponding < ArgumentError; end
  class ParticipantChanged < ArgumentError; end

  def trigger_agent_response!(agent, wake_source_kinds: [], requested_by_user: nil, requested_by_agent: nil)
    raise ArgumentError, "Resident not in this conversation" unless agents.include?(agent)
    agent.require_conversation_runtime!
    raise ArgumentError, "This chat does not support manual responses" unless manual_responses?
    raise ArgumentError, "This conversation is archived or deleted" unless respondable?
    raise AlreadyResponding, "#{agent.name} is already responding" if agent_response_active?(agent)

    if AgentRuntimeInteraction.live_activity_enabled?
      AgentRuntimeInteraction.reserve!(agent: agent, chat: self, enqueue: true, wake_source_kinds: wake_source_kinds,
        requested_by_user: requested_by_user, requested_by_agent: requested_by_agent)
    else
      # After the commit: the queue has its own database, so a job enqueued
      # inside the caller's transaction would survive its rollback, and the
      # caller trying again would ask twice.
      ActiveRecord.after_all_transactions_commit do
        ManualAgentResponseJob.perform_later(self, agent, wake_source_kinds: wake_source_kinds)
      end
      true
    end
  end

  def trigger_all_agents_response!
    raise ArgumentError, "This chat does not support manual responses" unless manual_responses?
    raise ArgumentError, "No residents in this conversation" if agents.empty?
    raise ArgumentError, "This conversation is archived or deleted" unless respondable?

    # Get agent IDs in a consistent order
    ordered_agents = agents.order(:id).to_a
    unless ordered_agents.any?(&:eligible_for_conversation?)
      raise Agent::RuntimeAvailability::Unavailable.new("No available residents in this conversation", code: "no_available_agents")
    end
    active_agent = ordered_agents.find { |agent| agent.eligible_for_conversation? && agent_response_active?(agent) }
    raise AlreadyResponding, "#{active_agent.name} is already responding" if active_agent

    agent_ids = ordered_agents.map(&:id)

    # Wake every resident at once (see AllAgentsResponseJob#dispatch_all).
    AllAgentsResponseJob.perform_later(self, agent_ids)
  end

  # The trigger entry points (the agent button, a resident's agent_trigger
  # knock) use these. A resident who is already responding here, or is being
  # backed up, is not refused: the request becomes a PendingWake, released as
  # one run when that finishes. Everything else trigger_agent_response! refuses is
  # still refused. Returns :triggered or :queued.
  def request_agent_response!(agent, requested_by:, user: nil, requester_agent: nil, wake_source_kinds: nil)
    wake_source_kinds ||= WakeProvenance.for(user: user, requester_agent: requester_agent)
    with_lock(PendingWake::DECISION_LOCK) do
      trigger_agent_response!(agent, wake_source_kinds: wake_source_kinds, requested_by_user: requester_agent ? nil : user,
        requested_by_agent: requester_agent)
      :triggered
    rescue AlreadyResponding, Agent::RuntimeAvailability::HeldForBackup
      PendingWake.queue!(chat: self, agent: agent, requested_by: requested_by, user: user, requester_agent: requester_agent,
        wake_source_kinds: wake_source_kinds)
      :queued
    end
  end

  # Ask all, with the same rule per resident: the free ones are woken now, the
  # busy ones are queued. Returns { triggered: [agents], queued: [agents] }.
  # except_agent_ids: residents left out, because the asking resident's post
  # already handed off to them (MessageHandoff).
  def request_all_agents_response!(requested_by:, user: nil, requester_agent: nil, except_agent_ids: [])
    raise ArgumentError, "This chat does not support manual responses" unless manual_responses?
    raise ArgumentError, "No residents in this conversation" if agents.empty?
    raise ArgumentError, "This conversation is archived or deleted" unless respondable?

    with_lock(PendingWake::DECISION_LOCK) do
      ordered_agents = agents.where.not(id: except_agent_ids).order(:id).to_a
      unless ordered_agents.any?(&:eligible_for_conversation?)
        raise Agent::RuntimeAvailability::Unavailable.new("No available residents in this conversation", code: "no_available_agents")
      end
      busy, free = ordered_agents.partition { |agent| agent.eligible_for_conversation? && agent_must_wait?(agent) }
      busy.each do |agent|
        PendingWake.queue!(chat: self, agent: agent, requested_by: requested_by, user: user, requester_agent: requester_agent)
      end
      if free.any?
        options = { wake_source_kinds: WakeProvenance.for(user: user, requester_agent: requester_agent) }
        options[:requested_by_user] = user if user && !requester_agent
        options[:requested_by_agent] = requester_agent if requester_agent
        AllAgentsResponseJob.perform_later(self, free.map(&:id), **options)
      end
      { triggered: free, queued: busy }
    end
  end

  # Can't start a run here this moment, but will be able to shortly without
  # anyone doing anything: a request for them is held, not dropped.
  def agent_must_wait?(agent)
    agent_response_active?(agent) || Backup::VmResident.held?(agent)
  end

  # Mentioned residents who are eligible but must wait (agent_must_wait?): the ones
  # mentioned_agent_ids skips, and a mention queues instead.
  def busy_mentioned_agents(content)
    mentioned_agents(content).select { |agent| agent_must_wait?(agent) }
  end

  # Queue a wake for each of these residents. They were busy when the message
  # was read; a run that has finished since is covered by queue!'s own
  # after-commit release. Returns the residents queued.
  def queue_wakes_for_busy!(busy_agents, requested_by:, message:)
    return [] if busy_agents.empty?

    with_lock(PendingWake::DECISION_LOCK) do
      busy_agents.each do |agent|
        PendingWake.queue!(chat: self, agent: agent, requested_by: requested_by, message: message)
      end
    end
  end

  # The room's only resident, or nil when it has none or several.
  def sole_resident
    residents = agents.limit(2).to_a
    residents.one? ? residents.first : nil
  end

  # The residents a human message asks for, in mention order: eligible and not
  # able to start now (agent_must_wait?). Resolved once, when the message is accepted (#94 B,
  # step 4b-ii); an edit never re-resolves them.
  def mentioned_agent_ids(content)
    mentioned_agents(content).reject { |agent| agent_must_wait?(agent) }.map(&:id)
  end

  # Resolve duplicate names before deciding whether to wake now or queue.
  # Humans are not mention targets; only eligible residents in this chat count.
  # Keep the existing mention syntax and order, choosing the lowest database ID
  # for each case-insensitive name regardless of when it was created.
  def mentioned_agents(content)
    return [] if content.blank? || !manual_responses?

    agents.sort_by(&:id).select { |agent|
      agent.eligible_for_conversation? && content.match?(/@#{Regexp.escape(agent.name)}\b/i)
    }.uniq { |agent|
      agent.name.downcase
    }.sort_by { |agent|
      content.index(/@#{Regexp.escape(agent.name)}\b/i)
    }
  end
  private :mentioned_agents

  # The conversation's recent runtime interactions, oldest first, with
  # in-flight live runs reconciled first so a lost run doesn't show as
  # working. Shared by the web activity panel and the app API.
  def activity_timeline(limit: 20)
    scope = agent_runtime_interactions.includes(:agent_runtime_attempts, agent: { avatar_attachment: :blob })
    active = scope.where(finished_at: nil).where.not(run_id: nil).to_a
    active.each(&:reconcile_activity!)
    # Reconciling can change a live run's attempts; read those fresh.
    active.each { |interaction| interaction.association(:agent_runtime_attempts).reset }
    (active + scope.recent.limit(limit).to_a).uniq
      .sort_by { |interaction| [ interaction.created_at, interaction.id ] }
  end

  def agent_response_active?(agent)
    agent_runtime_interactions.where(agent: agent, finished_at: nil).each(&:reconcile_activity!)
    agent_runtime_interactions
      .where(agent: agent, trigger_kind: "conversation", finished_at: nil)
      .active
      .exists? || QuietWake.in_flight?(agent, self)
  end

  # The last message a run of this resident here was shown, counting only
  # runs that reached the runtime, as the transcript delta does; nil with none.
  # A held wake with nothing past it is dropped (PendingWake#unseen_messages?),
  # and a handoff at or below it was delivered (MessageHandoff).
  def agent_transcript_cursor(agent)
    agent_runtime_interactions
      .where(agent: agent, trigger_kind: "conversation")
      .where(transport_status: 200...300, runtime_status: "ok")
      .maximum(:last_included_message_id)
  end

  # Queue moderation for all unmoderated messages with content
  def queue_moderation_for_all_messages
    unmoderated = messages.where(moderated_at: nil).where.not(content: [ nil, "" ])
    unmoderated.find_each { |message| ModerateMessageJob.perform_later(message) }
    unmoderated.count
  end

  private

  # A conversation can stay in a room that is archived, but none can be put there.
  def room_is_not_archived
    errors.add(:room, "#{room.name} is archived") if room&.archived?
  end

  def room_belongs_to_account
    errors.add(:room, "must belong to this account") if room && room.account_id != account_id
  end

  def visual_tag_belongs_to_account
    if visual_tag && visual_tag.account_id != account_id
      errors.add(:visual_tag, "must belong to this account")
    end
  end

  def configure_defaults
    unless ai_model_id.present? || model_id_string.present?
      self.model_id = "openrouter/auto"
    end
  end

  def model_must_be_present
    if ai_model.blank? && model_id_string.blank?
      errors.add(:model_id, "can't be blank")
    end
  end

end
