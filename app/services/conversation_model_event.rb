# The room's record that a resident's model changed, or cannot be used. These
# are platform-authored lines (role "system", no author), so nobody mistakes
# them for something the resident said, and the transcript shows who changed
# what and when without any separate bookkeeping column.
class ConversationModelEvent

  # from and to are { model_id:, effort: }, nil meaning the resident's usual.
  # The efforts are named whenever they differ or the conversation chose one,
  # so a change of effort alone on the same model still says what changed.
  def self.changed!(seat:, from:, to:, by:)
    agent = seat.agent
    to_model_id = to[:model_id]
    before, after = [ from, to ].map { |choice| effort_label(agent, choice) }
    name_efforts = before != after || from[:effort] || to[:effort]
    before = after = nil unless name_efforts
    content = "#{agent.name} will run on #{describe(agent, to, after)} in this conversation from its next turn, " \
      "instead of #{describe(agent, from, before).delete_suffix(',')}. Changed by #{actor_label(by)}."
    if ResidentFallback::Selection.paid_model?(to_model_id)
      base = ResidentFallback::Selection.base_id(to_model_id)
      content += " It is billed to the account's OpenRouter key at API rates " \
        "(#{ResidentFallback::Models.rate_label(base)}), not the subscription, " \
        "and answers only a person's turn here, not rhythms or other residents."
    end
    seat.chat.messages.create!(role: "system", content: content)
  end

  def self.unavailable!(chat:, agent:, selection:)
    chat.messages.create!(
      role: "system",
      content: "#{agent.name} did not respond: the model selected for this conversation, " \
        "#{selection.label}, #{selection.problem}. Choose another model from #{agent.name}'s button, " \
        "or \"Use resident default\" (#{agent.model_label})."
    )
  end

  # Agents::ModelSuccession moved a pin that had left the resident's list to
  # its successor. Written in the same transaction as the move, so the line
  # exists exactly when the move does.
  def self.moved_forward!(seat:, from_model_id:, to_model_id:, rhythm: nil)
    agent = seat.agent
    from = Agent.label_for_model(from_model_id)
    to = Agent.label_for_model(to_model_id)
    content = "#{agent.name}'s model in this conversation moved from #{from} to #{to}, " \
      "because #{from} is no longer on #{agent.name}'s list of models for conversations."
    content += " The rhythm \"#{rhythm.title}\" will use #{to} from now on too." if rhythm
    content += " Choose another from #{agent.name}'s button to change it."
    seat.chat.messages.create!(role: "system", content: content)
  end

  # Agents::ModelSuccession found no newer model in the pin's line on the
  # resident's list, so the seat now follows the resident's default.
  def self.fell_back_to_default!(seat:, from_model_id:, rhythm: nil)
    agent = seat.agent
    from = Agent.label_for_model(from_model_id)
    content = "#{agent.name}'s model in this conversation is now its default, #{agent.model_label}, " \
      "because #{from} is no longer on #{agent.name}'s list of models for conversations " \
      "and nothing newer in its line is."
    content += " The rhythm \"#{rhythm.title}\" will use the default from now on too." if rhythm
    content += " Choose another from #{agent.name}'s button to change it."
    seat.chat.messages.create!(role: "system", content: content)
  end

  # One side of a change, with its effort when that is worth naming. A chosen
  # effort and the usual one can be the same value; the words say which, so
  # going from one to the other never repeats the last line (Message refuses a
  # repeat, which would undo the change; Mira, #1579).
  def self.describe(agent, choice, effort)
    at = choice[:effort] ? " at #{effort} effort" : " at the usual #{effort} effort" if effort
    choice[:model_id] ? "#{Agent.label_for_model(choice[:model_id])}#{at}" : "its default, #{agent.model_label}#{at},"
  end

  # The effort a choice comes to, with the provider's default named, or nil
  # for a model without the setting.
  def self.effort_label(agent, choice)
    id = choice[:model_id] || agent.model_id
    effort = choice[:effort] || agent.usual_effort_for(id)
    return effort unless effort.blank? || effort == "default"

    Chat.reasoning_effort_config(ResidentFallback::Selection.base_id(id))&.fetch(:default)&.to_s
  end

  def self.actor_label(by)
    case by
    when Agent then "#{by.name} (the resident)"
    when User then by.full_name.presence || by.email_address
    else by.to_s
    end
  end

end
