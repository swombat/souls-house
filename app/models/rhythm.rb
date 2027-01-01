class Rhythm < ApplicationRecord

  include ObfuscatesId

  Result = Struct.new(:status, :occurrence, :reason, keyword_init: true) do
    def created? = status == :created
    def duplicate? = status == :duplicate
    def success? = status.in?(%i[created duplicate active held quiet])
  end

  SCHEDULE_FIELDS = %w[cadence time_of_day times_of_day weekday month_day month timezone].freeze
  CLOCK_TIME = /\A(?:[01]\d|2[0-3]):[0-5]\d\z/
  MAX_DAILY_TIMES = 12
  # Where an occurrence opens: the account's resident default room, Main on
  # purpose, or the named room.
  ROOM_CHOICES = %w[resident_default main room].freeze
  # The skip code a quiet slot records; the allowance brake (#950) records
  # skipped_allowance beside it.
  QUIET_SKIP_REASON = "skipped_quiet".freeze

  belongs_to :account
  belongs_to :room, optional: true
  belongs_to :creator, class_name: "User", optional: true
  belongs_to :creator_agent, class_name: "Agent", optional: true
  has_many :rhythm_agents, dependent: :destroy
  # Selecting residents through agent_ids= deletes the join rows directly,
  # without RhythmAgent's destroy callbacks, so a guest dropped that way
  # refreshes its home's Guest residents card from here (#733).
  has_many :agents, through: :rhythm_agents, after_remove: :refresh_removed_guest_home
  has_many :holds, class_name: "RhythmHold", dependent: :destroy
  has_many :open_holds, -> { open }, class_name: "RhythmHold"
  has_many :occurrences, class_name: "RhythmOccurrence", dependent: :nullify

  enum :cadence, %w[daily weekly monthly yearly].index_with(&:itself), validate: true
  enum :room_choice, ROOM_CHOICES.index_with(&:itself), prefix: :room_choice, validate: true

  validates :title, :timezone, presence: true
  validates :opening, presence: true, unless: -> { validation_context == :preview }
  validates :title, length: { maximum: 255 }
  validates :opening, length: { maximum: 20_000 }
  validates :time_of_day, presence: true, format: { with: CLOCK_TIME }, if: -> { self[:times_of_day].nil? }
  validate :valid_schedule_times, unless: -> { self[:times_of_day].nil? }
  validates :next_run_at, presence: true, unless: -> { errors.include?(:times_of_day) }
  validates :timezone, inclusion: { in: ActiveSupport::TimeZone.all.map(&:name) }
  validates :weekday, inclusion: { in: 0..6 }, if: :weekly?
  validates :month_day, inclusion: { in: 1..31 }, if: -> { monthly? || yearly? }
  validates :month, inclusion: { in: 1..12 }, if: :yearly?
  validates :append_date, inclusion: { in: [ true, false ] }
  validates :agents, length: { minimum: 1 }, on: :create, unless: -> { validation_context == :preview }
  validate :one_creator
  validate :residents_present_in_account, if: :new_record?
  validate :resident_models_valid, if: -> { @pending_resident_models }
  validate :room_choice_valid
  validate :quiet_gate_rooms_valid

  before_validation :resolve_room_public_id
  before_validation :clear_room_unless_named
  before_validation :reset_next_run, if: :schedule_changed?
  before_validation :clear_quiet_watermark, if: -> { will_save_change_to_quiet_gate? && !quiet_gate? }
  after_save :apply_resident_models, if: -> { @pending_resident_models }
  after_commit :broadcast_rhythm_activity, on: [ :create, :update, :destroy ]

  scope :due, ->(now = Time.current) { where(next_run_at: ..now) }

  # The residents a human may select: eligible residents of the account or
  # its accepted guests. An id outside that set raises RecordNotFound, so a
  # foreign or ineligible selection fails closed rather than being dropped.
  # Every id must decode to exactly one resident: an undecodable or malformed
  # id is not found too, rather than silently dropped or an error.
  def self.selectable_resident_ids(account, ids)
    ids = Array(ids).reject(&:blank?)
    decoded = ids.map { |id| decode_resident_id(id) }
    raise ActiveRecord::RecordNotFound, "Couldn't find every selected resident" if decoded.include?(nil)

    account.conversation_agents.eligible_for_conversation.find(decoded).map(&:id)
  end

  def self.decode_resident_id(id)
    case id
    when Integer then id if id.positive?
    when /\A[1-9]\d*\z/ then id.to_i
    when String
      numbers = Agent.hashids.decode(id)
      numbers.first if numbers.one?
    end
  rescue Hashids::InputError
    nil
  end
  private_class_method :decode_resident_id

  # Form and API attributes carry the named room as its public id under
  # room_id; the model takes it as room_public_id, so a raw database id is
  # never accepted.
  def self.public_room_attributes(attributes)
    return attributes unless attributes.key?(:room_id) || attributes.key?(:quiet_gate_room_ids)

    attributes = attributes.dup
    attributes[:room_public_id] = attributes.delete(:room_id) if attributes.key?(:room_id)
    if attributes.key?(:quiet_gate_room_ids)
      attributes[:quiet_gate_room_public_ids] = attributes.delete(:quiet_gate_room_ids)
    end
    attributes
  end

  # A model per selected resident, as { resident id => model id or "default" }.
  # Keys decode like selectable_resident_ids and fail closed the same way.
  def self.decode_resident_models(models)
    hash = models.respond_to?(:to_unsafe_h) ? models.to_unsafe_h : models.to_h
    hash.each_with_object({}) do |(id, model_id), decoded|
      agent_id = decode_resident_id(id.to_s)
      raise ActiveRecord::RecordNotFound, "Couldn't find every resident in resident_models" unless agent_id

      decoded[agent_id] = model_id.nil? ? nil : model_id.to_s
    end
  end

  def resident_ids = agent_ids

  # The named room by its public id, as the form and the API send it. It is
  # looked up only among this rhythm's account's rooms, so another account's
  # room is never loaded (nor its name echoed back in a refused form): it is
  # simply not found. A value that is not a room id of this account is kept
  # as an error rather than dropped. Resolution waits for the account when
  # attributes are assigned before it.
  def room_public_id=(value)
    @room_public_id_value = value
    @room_public_id_pending = true
    resolve_room_public_id if account
  end

  def room_public_id = room&.to_param

  # The rooms that narrow the quiet gate, by public id as the form and the API
  # send them. Only this account's rooms resolve; anything else is an error,
  # never silently dropped.
  def quiet_gate_room_public_ids=(values)
    values = Array(values).reject(&:blank?)
    @quiet_gate_room_ids_invalid = false
    ids = values.map do |value|
      decoded = value.is_a?(String) && value.match?(/\A[a-zA-Z]+\z/) ? Room.hashids.decode(value) : []
      decoded.one? && Room.encode_id(decoded.first) == value ? decoded.first : nil
    end
    @quiet_gate_room_ids_invalid = ids.include?(nil)
    self.quiet_gate_room_ids = ids.compact.uniq
  end

  def quiet_gate_room_public_ids = quiet_gate_room_ids.map { |id| Room.encode_id(id) }

  # The room the next occurrence opens in; nil is Main. A named room that has
  # been removed falls back to the account's default room.
  def occurrence_room
    chosen = case room_choice
    when "main" then nil
    when "room" then room || account.resident_room
    else account.resident_room
    end
    chosen if chosen.nil? || chosen.account_id == account_id
  end

  # The rhythm chose a named room that no longer exists.
  def room_removed?
    room_choice_room? && room_id.nil?
  end

  def resident_ids=(ids)
    self.agent_ids = ids
  end

  # Choose the model each selected resident runs on in this rhythm's
  # conversations, as { agent id => model id, or nil/"default" to follow the
  # resident's default }. Residents left out keep what they had. Applied on
  # save; a resident outside the selection or a model off its allowlist is a
  # validation error.
  def resident_models=(models)
    @pending_resident_models = models.to_h.transform_keys(&:to_i)
  end

  attr_reader :pending_resident_models

  # { agent id => model id or nil } for the current selection.
  def resident_models
    rhythm_agents.to_h { |seat| [ seat.agent_id, seat.model_id ] }
  end

  # How a human's form save lands: validate, then restart the schedule from
  # now. Returns false, with errors, when the rhythm is invalid.
  def save_from_form
    return false unless valid?

    self.next_run_at = next_occurrence(after: Time.current)
    save!
  end

  # A form edit of a saved rhythm. Assigning a selection writes its join rows
  # at once, so the whole edit runs in its own savepoint and is undone when
  # the rhythm is invalid: a rejected edit changes nothing. Returns false,
  # with errors, in that case.
  def update_from_form(attributes)
    saved = false
    transaction(requires_new: true) do
      assign_attributes(attributes)
      saved = save_from_form
      raise ActiveRecord::Rollback unless saved
    end
    saved
  end

  def manageable_by?(user)
    user.present? && (creator_id == user.id || account.owned_by?(user))
  end

  def manageable_by_agent?(agent)
    agent.present? && creator_agent_id == agent.id && account.conversation_agents.exists?(agent.id)
  end

  def join!(agent:, model_id: :unchanged)
    with_lock do
      next Result.new(status: :forbidden) unless account.conversation_agents.exists?(agent.id)
      agent.require_conversation_runtime!
      seat = rhythm_agents.find_or_create_by!(agent: agent)
      seat.update!(model_id: model_id) unless model_id == :unchanged
      Result.new(status: held? ? :held : :active)
    end
  end

  def leave!(agent:)
    with_lock do
      rhythm_agents.where(agent: agent).destroy_all
      # Never remove a departing resident's holds, nor delete their invitation.
      # An empty selection is not held: each slot is skipped with its reason.
      Result.new(status: held? ? :held : :active)
    end
  end

  def held?
    open_holds.exists?
  end

  def next_occurrence(after: Time.current)
    Rhythm::Schedule.new(self).next_occurrence(after: after)
  end

  # A nil list is the original single-time representation; no data rewrite or
  # schedule reset is needed for existing rows.
  def times_of_day
    self[:times_of_day] || [ time_of_day ]
  end

  def assign_attributes(attributes)
    if attributes.respond_to?(:keys) && (attributes[:times_of_day] || attributes["times_of_day"])
      attributes = attributes.except(:time_of_day, "time_of_day")
    end
    super(attributes)
  end

  def times_of_day=(values)
    return self[:times_of_day] = nil if values.nil?

    if values.is_a?(Array) && values.any? && values.all? { |value| value.is_a?(String) && CLOCK_TIME.match?(value) }
      values = values.sort
      self.time_of_day = values.first
      self[:times_of_day] = values.size == 1 ? nil : values
    else
      self[:times_of_day] = values
    end
  end

  def preview_title(at: Time.current)
    return title unless append_date?

    format = times_of_day.size > 1 ? "%-d %b %Y, %H:%M" : "%-d %b %Y"
    "#{title} — #{at.in_time_zone(timezone).strftime(format)}"
  end

  # The rhythm row lock protects both schedule advancement and manual request
  # identity. The database indexes are a second guard. Re-delivery of a sweep
  # never creates another room for the same scheduled instant.
  def fire!(now: Time.current, manual: false, request_key: nil, requested_by_user: nil)
    if manual && (!request_key.is_a?(String) || request_key.blank? || request_key.length > 128)
      return Result.new(status: :invalid_request, reason: "A manual start requires a request key of at most 128 characters")
    end

    human_requested = manual && requested_by_user.is_a?(User)
    # A quiet slot must not even probe the provider. Check cheaply under the
    # row lock, release it for telemetry, then recheck admission before firing.
    preflight = with_lock { admission_result(now: now, manual: manual, request_key: request_key) }
    return preflight if preflight

    if !human_requested
      models = resident_models
      agents.each do |agent|
        Agents::AllowanceBrake.prepare(agent, model_id: models[agent.id],
          essential: Agents::AllowanceBrake.essential_for?(self, agent))
      end
    end
    occurrence = nil
    result = with_lock do
      refusal = admission_result(now: now, manual: manual, request_key: request_key)
      next refusal if refusal

      if (reason = Agents::AllowanceBrake.rhythm_reason(self, human_requested: human_requested))
        update!(next_run_at: next_occurrence(after: now), last_skipped_at: now, last_skip_reason: reason) unless manual
        next Result.new(status: :unavailable, reason: reason)
      end

      scheduled_for = manual ? now : Rhythm::Schedule.new(self).latest_occurrence(at: now)
      # An explicit next_run_at may be later than the calendar's previous slot.
      scheduled_for = [ scheduled_for, next_run_at ].max unless manual
      if !manual && (existing = occurrences.find_by(manual: false, scheduled_for: scheduled_for))
        update!(next_run_at: next_occurrence(after: now))
        next Result.new(status: :duplicate, occurrence: existing)
      end

      occurrence_title = preview_title(at: scheduled_for)
      chat = account.chats.create_with_message!(
        { title: occurrence_title, manual_responses: true, room: occurrence_room },
        message_content: creator_agent ? nil : opening, user: creator, agent_ids: agents.order(:id).ids,
        automatic_response: false
      )
      apply_seat_models(chat)
      if creator_agent
        chat.messages.create!(role: "assistant", agent: creator_agent, content: opening,
          suppress_automatic_dispatch: true)
      end
      message = chat.messages.first!
      MessageDispatch.accept!(message: message, target_agent_ids: chat.agents.order(:id).ids, kind: "rhythm")
      occurrence = occurrences.create!(
        chat: chat, message: message, creator: creator, creator_agent: creator_agent, creator_label: creator_label,
        title: occurrence_title, rhythm_title: title, opening: opening, scheduled_for: scheduled_for,
        manual: manual, human_requested: human_requested, request_key: manual ? request_key : nil
      )
      fired = { last_skipped_at: nil, last_skip_reason: nil }
      # Only a scheduled run moves the baseline: a manual start bypasses the
      # gate and leaves it where it was, so news that arrived before it still
      # wakes the next scheduled slot.
      fired[:quiet_watermark_message_id] = Rhythm::QuietGate.new(self).settled_watermark(now) if quiet_gate? && !manual
      fired[:next_run_at] = next_occurrence(after: now) unless manual
      update!(fired)
      Result.new(status: :created, occurrence: occurrence)
    end
    result
  rescue StandardError => error
    # Rails callbacks can fail after commit. A committed occurrence is accepted,
    # not permission to create another room when the caller retries.
    raise unless occurrence&.id && RhythmOccurrence.exists?(occurrence.id)

    Rails.logger.warn "[Rhythm] #{id} occurrence accepted; after-commit step failed: #{error.class}: #{error.message}"
    Result.new(status: :created, occurrence: occurrence.reload)
  end

  def pause!(holder:, reason:)
    with_lock do
      attributes = holder_attributes(holder)
      next Result.new(status: :forbidden) unless attributes

      hold = open_holds.find_or_initialize_by(attributes)
      hold.reason = reason
      hold.save!
      Result.new(status: :held, reason: reason)
    end
  end

  def resume!(holder:)
    with_lock do
      if holder.is_a?(Agent)
        # Selection changes never erase a resident's hold. Its author can still
        # release it after being removed from the selection or guest membership.
        own_holds = open_holds.where(kind: "agent", agent_id: holder.id)
        next Result.new(status: :forbidden) unless own_holds.exists?

        released = own_holds.update_all(released_at: Time.current, updated_at: Time.current)
      elsif holder.is_a?(User) && manageable_by?(holder)
        released = open_holds.where(kind: "human").update_all(released_at: Time.current, updated_at: Time.current)
      else
        next Result.new(status: :forbidden)
      end
      # Bulk releases skip hold callbacks. Another author's hold can remain,
      # so the rhythm itself need not be saved. Wait for the outer commit.
      if released.positive?
        activity_account = account
        ActiveRecord.after_all_transactions_commit { RhythmActivity.broadcast_for(activity_account) }
      end
      if held?
        Result.new(status: :held)
      else
        update!(next_run_at: next_occurrence(after: Time.current))
        Result.new(status: :active)
      end
    end
  end

  private

  # Caller holds this rhythm's row lock; this is database-only.
  def admission_result(now:, manual:, request_key:)
    if manual && (existing = occurrences.find_by(manual: true, request_key: request_key))
      return Result.new(status: :duplicate, occurrence: existing)
    end
    return Result.new(status: :held, reason: "This rhythm has open holds") if held?
    return Result.new(status: :not_due) unless manual || next_run_at <= now

    if (reason = unavailable_reason)
      update!(next_run_at: next_occurrence(after: now), last_skipped_at: now, last_skip_reason: reason) unless manual
      return Result.new(status: :unavailable, reason: reason)
    end
    if !manual && quiet_gate? && quiet_watermark_message_id &&
        !(gate = Rhythm::QuietGate.new(self)).news_after?(quiet_watermark_message_id)
      update!(next_run_at: next_occurrence(after: now), last_skipped_at: now, last_skip_reason: QUIET_SKIP_REASON,
        quiet_watermark_message_id: [ quiet_watermark_message_id, gate.settled_watermark(now) ].max)
      return Result.new(status: :quiet, reason: QUIET_SKIP_REASON)
    end
    nil
  end

  def refresh_removed_guest_home(agent)
    GuestDirectory.refresh!([ agent.account_id ]) if agent.account_id != account_id
  end

  def broadcast_rhythm_activity
    RhythmActivity.broadcast_for(account)
  end

  # Each resident's rhythm model becomes its seat model before anyone is
  # woken, so the first turn already runs on it. Agents::ModelSelection reads
  # the seat when the turn starts and reports a selection that has stopped
  # being valid rather than quietly using the default. A rhythm seat with no
  # model means the resident's own default, so it also clears a model the
  # room's default seeded (RoomModelDefault): the rhythm's choice wins. The
  # room's effort stays only when the rhythm runs on the model it came with.
  def apply_seat_models(chat)
    rhythm_agents.find_each do |seat|
      chat.chat_agents.where(agent_id: seat.agent_id).update_all([
        "reasoning_effort = CASE WHEN model_id IS NOT DISTINCT FROM :model THEN reasoning_effort END, model_id = :model",
        { model: seat.model_id }
      ])
    end
  end

  def resident_models_valid
    selected = agents.to_a.index_by(&:id)
    @pending_resident_models.each do |agent_id, model_id|
      agent = selected[agent_id]
      unless agent
        errors.add(:resident_models, "can only name residents selected for this rhythm")
        next
      end
      model_id = model_id.to_s.strip
      next if model_id.blank? || model_id == "default"
      # Keeping a pin that has since left the allowlist is allowed: an edit to
      # something else must not fail on it. It is reported at run time.
      next if persisted? && rhythm_agents.where(agent_id: agent_id).pick(:model_id) == model_id
      if (problem = agent.model_selection_problem(model_id))
        errors.add(:resident_models, "#{Agent.label_for_model(model_id)} #{problem}")
      end
    end
  end

  def apply_resident_models
    models = @pending_resident_models
    @pending_resident_models = nil
    models.each do |agent_id, model_id|
      rhythm_agents.find_by!(agent_id: agent_id).update!(model_id: model_id)
    end
  end

  def one_creator
    if creator && creator_agent
      errors.add(:creator, "must be either a human or a resident, not both")
    elsif new_record? && !creator && !creator_agent
      errors.add(:creator, "must be present")
    end
  end

  def resolve_room_public_id
    return unless @room_public_id_pending

    @room_public_id_pending = false
    value = @room_public_id_value
    @room_public_id_invalid = false
    if value.blank?
      self.room = nil
    elsif account && value.is_a?(String) && value.match?(/\A[a-zA-Z]+\z/) &&
        (decoded = Room.hashids.decode(value)).one? && Room.encode_id(decoded.first) == value
      self.room = account.rooms.find_by(id: decoded.first)
      @room_public_id_invalid = room.nil?
    else
      self.room = nil
      @room_public_id_invalid = true
    end
  end

  def clear_quiet_watermark
    self.quiet_watermark_message_id = nil
  end

  def quiet_gate_rooms_valid
    if @quiet_gate_room_ids_invalid ||
        (quiet_gate_room_ids.present? && account && account.rooms.where(id: quiet_gate_room_ids).count != quiet_gate_room_ids.size)
      errors.add(:quiet_gate_room_ids, "must be rooms of this account")
    end
  end

  def clear_room_unless_named
    self.room = nil unless room_choice_room?
  end

  # Checked when the choice or the room is being set, so a rhythm whose room
  # was removed still saves other edits (and keeps falling back).
  def room_choice_valid
    return unless room_choice_room?
    return unless new_record? || @room_public_id_invalid ||
      will_save_change_to_room_choice? || will_save_change_to_room_id?

    if @room_public_id_invalid || (room && room.account_id != account_id)
      errors.add(:room, "must be a room of this account")
    elsif room.nil?
      errors.add(:room, "must be chosen")
    elsif room.archived?
      errors.add(:room, "#{room.name} is archived")
    end
  end

  def creator_label
    creator_agent&.name || creator&.full_name.presence || creator&.email_address&.split("@")&.first
  end

  def holder_attributes(holder)
    case holder
    when User
      { kind: "human", user_id: holder.id } if manageable_by?(holder)
    when Agent
      { kind: "agent", agent_id: holder.id } if agents.exists?(holder.id) || manageable_by_agent?(holder)
    end
  end

  def unavailable_reason
    if creator_agent
      return "creator_not_member" unless account.conversation_agents.exists?(creator_agent.id)
      return "billing_hold" if creator_agent.reload.billing_held?
      return "creator_unavailable" unless creator_agent.eligible_for_conversation?
      return "creator_paused" if creator_agent.paused?
    else
      return "creator_not_member" unless creator&.confirmed_accounts&.exists?(account_id)
    end
    return "live_activity_disabled" unless AgentRuntimeInteraction.live_activity_enabled?
    selected = agents.reload.to_a
    return "no_selected_residents" if selected.empty?

    present_ids = account.conversation_agents.where(id: selected.map(&:id)).ids
    selected.each do |agent|
      return "resident_not_present: #{agent.name}" unless present_ids.include?(agent.id)
      return "billing_hold: #{agent.name}" if agent.billing_held?
      return "resident_unavailable: #{agent.name}" unless agent.eligible_for_conversation?
      return "resident_paused: #{agent.name}" if agent.paused?
    end
    nil
  end

  def residents_present_in_account
    return unless account
    selected_ids = agents.map(&:id)
    present_ids = account.conversation_agents.where(id: selected_ids).ids
    errors.add(:agents, "must be residents of this account or accepted guests") unless (selected_ids - present_ids).empty?
  end

  def schedule_changed?
    new_record? || SCHEDULE_FIELDS.any? { |field| will_save_change_to_attribute?(field) }
  end

  def valid_schedule_times
    return errors.add(:times_of_day, "must contain 1 to #{MAX_DAILY_TIMES} times") unless times_of_day.is_a?(Array) && times_of_day.size.in?(1..MAX_DAILY_TIMES)
    return errors.add(:times_of_day, "must contain valid HH:MM times") unless times_of_day.all? { |t| t.is_a?(String) && CLOCK_TIME.match?(t) }
    return errors.add(:times_of_day, "must contain distinct times") unless times_of_day.uniq == times_of_day
    return errors.add(:times_of_day, "can contain several times only for a daily rhythm") if !daily? && times_of_day.many?
    if times_of_day.many? && time_of_day != times_of_day.first
      errors.add(:time_of_day, "cannot change a multi-time schedule; send times_of_day instead")
    end
  end

  def reset_next_run
    # Let validations report malformed input instead of failing date arithmetic.
    return unless %w[daily weekly monthly yearly].include?(cadence)
    return unless ActiveSupport::TimeZone[timezone] && times_of_day.is_a?(Array) && times_of_day.size.in?(1..MAX_DAILY_TIMES)
    return unless times_of_day.all? { |t| t.is_a?(String) && CLOCK_TIME.match?(t) }
    return if weekly? && !weekday.in?(0..6)
    return if (monthly? || yearly?) && !month_day.in?(1..31)
    return if yearly? && !month.in?(1..12)

    self.next_run_at = next_occurrence(after: Time.current) unless new_record? && next_run_at.present?
  end

end
