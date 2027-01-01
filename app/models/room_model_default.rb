# The model and effort a resident starts on in new conversations in one room of
# an account (room nil is Main). It seeds the conversation seat when the resident
# joins (ChatAgent#model_id and #reasoning_effort), so the room's model button shows it and anyone
# may change it there afterwards. Changing a room's default never touches
# conversations that already exist, and a conversation moved into the room
# keeps the model it had.
#
# Only a model on the resident's list for conversations can be a room default;
# the resident's own default model means "no room default" and is not stored.
# A default that later stops being valid (the list changed) seeds new seats
# with its successor when the list carries one (Agents::ModelSuccession), and
# is skipped otherwise; either way the row stays as it was set and the Rooms
# page reports it, so whoever set it decides what it becomes.
#
# A row may set an effort without a model (model_id nil): the resident's own
# default model, at this effort here (Daniel, jyyWaj: Mira on Astra everywhere,
# medium in builds and high where people think). Such a seat still follows the
# resident's default when that changes.
class RoomModelDefault < ApplicationRecord

  belongs_to :account
  belongs_to :room, optional: true
  belongs_to :agent

  validates :model_id, presence: true, unless: :reasoning_effort?
  validates :agent_id, uniqueness: { scope: %i[account_id room_id] }
  validate :room_belongs_to_account
  validate :agent_is_a_resident_of_account
  validate :model_is_selectable
  validate :effort_is_offered

  # What a new seat starts with here: { model_id:, reasoning_effort: }, nil
  # for what the room leaves to the resident. The effort goes with the room's
  # model, so a model that can no longer be used takes its effort with it.
  def self.seat_attributes_for(account_id:, room_id:, agent:)
    default = find_by(account_id: account_id, room_id: room_id, agent_id: agent.id)
    return {} unless default

    model_id = default.usable_model_id
    return {} if default.model_id && model_id.nil?

    effort = default.reasoning_effort
    effort = nil if effort && Agent.effort_problem(model_id || agent.model_id, effort)
    { model_id: model_id, reasoning_effort: effort }
  end

  # The room's model for this resident, when there is one it can still use:
  # the default itself, or the successor of one that has left the list.
  def usable_model_id
    return unless model_id

    # The room's choice while the resident may still use it, then its
    # successor, then nil (the seat follows the resident's default). Equal to
    # today's default is still an explicit choice: a later change of default
    # must not move new seats away from what existing seats were given
    # (Mira and Reed, YmKggj, #1394).
    return model_id if agent.model_selection_problem(model_id).nil?

    Agents::ModelSuccession.successor_for(agent, model_id)
  end

  # Set the room default. nil, "default" or the resident's own default model
  # leaves the model to the resident; no effort (or "default") leaves it at the
  # resident's usual one. With neither the row is cleared. A model the room
  # already names stays named even once it is the resident's default, so
  # changing only its effort never unpins it (Mira, #1579); "default" does.
  # Returns the record, or nil when cleared.
  def self.set!(account:, room:, agent:, model_id:, effort: nil)
    model_id = model_id.to_s.strip
    existing = find_by(account: account, room: room, agent: agent)
    model_id = nil if model_id.blank? || model_id == "default" || (model_id == agent.model_id && model_id != existing&.model_id)
    effort = effort.to_s.strip
    effort = nil if effort.blank? || effort == "default"
    if model_id.nil? && effort.nil?
      existing&.destroy!
      return nil
    end

    record = existing || new(account: account, room: room, agent: agent)
    record.update!(model_id: model_id, reasoning_effort: effort)
    record
  end

  # The model this row comes to, with the resident's default filled in.
  def effective_model_id = model_id || agent.model_id

  def problem
    (model_id && agent.model_selection_problem(model_id)) ||
      (reasoning_effort && Agent.effort_problem(effective_model_id, reasoning_effort))
  end

  def summary
    [ Agent.label_for_model(effective_model_id), reasoning_effort && "at #{reasoning_effort} effort" ].compact.join(" ")
  end

  def as_json(_options = nil)
    {
      "room_id" => room&.to_param || "main",
      "agent_id" => agent.to_param,
      "model_id" => model_id,
      "reasoning_effort" => reasoning_effort,
      "label" => Agent.label_for_model(effective_model_id),
      "problem" => (problem && "#{Agent.label_for_model(effective_model_id)} #{problem}")
    }
  end

  private

  def room_belongs_to_account
    errors.add(:room, "must belong to this account") if room && room.account_id != account_id
  end

  def agent_is_a_resident_of_account
    errors.add(:agent, "must be a resident of this account") if agent && agent.account_id != account_id
  end

  def model_is_selectable
    return unless agent && model_id.present? && will_save_change_to_model_id?

    if (issue = agent.model_selection_problem(model_id))
      errors.add(:model_id, "#{Agent.label_for_model(model_id)} #{issue}")
    end
  end

  def effort_is_offered
    return unless agent && reasoning_effort? && (will_save_change_to_reasoning_effort? || will_save_change_to_model_id?)

    if (issue = Agent.effort_problem(effective_model_id, reasoning_effort))
      errors.add(:reasoning_effort, "#{Agent.label_for_model(effective_model_id)} #{issue}")
    end
  end

end
