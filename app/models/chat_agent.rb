class ChatAgent < ApplicationRecord

  include RhythmListingActivity

  SUMMARY_COOLDOWN = 5.minutes

  belongs_to :chat
  belongs_to :agent
  has_one :agent_bookmark, dependent: :nullify
  after_create :reattach_bookmark

  validates :agent_id, uniqueness: { scope: :chat_id }
  validate :agent_takes_part_in_account, on: :create
  # A private conversation's residents are chosen when it is made; nobody
  # is seated later, so its audience can't grow (eKmnrJ).
  validate :private_chat_seats_open, on: :create
  # A new seat starts on the room's model and effort for this resident, if it
  # has them.
  before_create :seed_from_room

  # A second seat ends a quiet rhythm run's solitude (Chat::QuietRhythmRun).
  after_create_commit -> { chat.announce_listing_change }
  # Leaving one resident can make a rhythm run quiet again: off the list, so
  # its room stops spinning for it.
  after_destroy_commit -> { chat.refresh_room_activity if chat.rhythm_run? }

  scope :closed_for_initiation, -> { where.not(closed_for_initiation_at: nil) }
  scope :open_for_initiation, -> { where(closed_for_initiation_at: nil) }

  def closed_for_initiation? = closed_for_initiation_at?

  def close_for_initiation!
    update!(closed_for_initiation_at: Time.current)
  end

  def reopen_for_initiation!
    update!(closed_for_initiation_at: nil)
  end

  def summary_stale?
    agent_summary_generated_at.nil? || agent_summary_generated_at < SUMMARY_COOLDOWN.ago
  end

  # Select the model this resident runs on in this conversation. nil (or
  # "default") follows the resident's default. Applies from the next turn; a
  # running turn keeps the model it started with. Returns false when nothing
  # changed. Raises ModelNotAllowed for a model the resident may not use, or
  # an effort the model does not offer.
  #
  # The effort is chosen with the model, and every choice states both:
  # choosing a model without an effort returns to the resident's usual effort
  # on it, so low on Sol is never carried over to Astra. With "default" the
  # effort applies to whatever the resident's default model is.
  class ModelNotAllowed < StandardError; end

  def select_model!(requested, by:, effort: nil)
    requested = requested.to_s.strip
    requested = nil if requested.blank? || requested == "default"
    # A paid model spends the owner's key: only a person may choose one
    # (jNyPne), never a resident for itself.
    if requested && (problem = agent.model_selection_problem(requested, paid: by.is_a?(User)))
      raise ModelNotAllowed, "#{Agent.label_for_model(requested)} #{problem}"
    end

    effort = effort.to_s.strip
    effort = nil if effort.blank? || effort == "default"
    runs_on = requested || agent.model_id
    if effort && (problem = Agent.effort_problem(runs_on, effort))
      raise ModelNotAllowed, "#{Agent.label_for_model(runs_on)} #{problem}"
    end

    with_lock do
      previous = { model_id: model_id, effort: reasoning_effort }
      selected = { model_id: requested, effort: effort }
      next false if previous == selected

      update!(model_id: requested, reasoning_effort: effort)
      ConversationModelEvent.changed!(seat: self, from: previous, to: selected, by: by)
      true
    end
  end

  def clear_borrowed_context!
    update_columns(borrowed_context_json: nil) if borrowed_context_json.present?
  end

  private

  def reattach_bookmark
    AgentBookmark.where(agent_id: agent_id, chat_id: chat_id, chat_agent_id: nil).update_all(chat_agent_id: id)
  end

  def seed_from_room
    return if model_id.present? || reasoning_effort.present? || chat.nil? || agent.nil?
    return unless agent.account_id == chat.account_id

    assign_attributes(RoomModelDefault.seat_attributes_for(account_id: chat.account_id, room_id: chat.room_id, agent: agent))
  end

  # A seat needs a resident hosted in the room's account, or a guest there.
  # The guest check share-locks the membership row until this seat commits;
  # GuestMembership#close_seats locks the same row for update first, so a
  # departure either waits for this seat and closes it, or wins and this
  # check fails. Neither order can leave a seat without a membership.
  def agent_takes_part_in_account
    return unless chat && agent
    if agent.visiting?
      return if VisitorAdmission.current.where(account_id: chat.account_id, agent_id: agent.id).lock("FOR SHARE").exists?

      return errors.add(:agent, "is not visiting this account")
    end
    return if agent.account_id == chat.account_id
    return if GuestMembership.where(account_id: chat.account_id, agent_id: agent.id).lock("FOR SHARE").exists?

    errors.add(:agent, "is not a resident or guest of this account")
  end

  def private_chat_seats_open
    return unless chat&.private?
    return if chat.new_record? || chat.opening_seats

    errors.add(:base, "Residents can't be added to a private conversation after it starts")
  end

end
