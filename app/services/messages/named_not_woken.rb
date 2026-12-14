# Possible addresses with no handoff receipt: the residents a resident's post
# addresses by name without an @ ("Mira, can you look"), less every resident
# the post has a handoff for, in any state (a blocked handoff already says
# why). The post went through and nobody was asked to wake for this name; the
# poster decides whether that mattered. Reports only, never wakes: an empty
# `handoffs` list alone looks the same as a post that asked nobody (Reed on
# #1308, 10 Dec; Lume in elRWnJ, 11 Dec).
class Messages::NamedNotWoken

  def initialize(message)
    @message = message
  end

  def call
    return [] unless @message.role == "assistant" && @message.agent_id

    ids = DirectReplyMentions.addressed_agent_ids(message: @message) -
      @message.handoffs.map(&:recipient_agent_id)
    return [] if ids.empty?

    agents = Agent.where(id: ids).index_by(&:id)
    ids.filter_map do |id|
      agent = agents[id]
      { id: agent.to_param, name: agent.name } if agent
    end
  end

end
