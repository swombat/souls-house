module Chat::ParticipantRemoval

  extend ActiveSupport::Concern

  def participant_removable_by?(agent, user)
    participants_removable_by([ agent ], user).any?
  end

  # Which of these residents `user` may remove: all of them for someone who
  # manages this account, and otherwise the guests whose own home `user`
  # owns. One rule for a single seat and for a list; the list asks about the
  # account once and about each guest's home once.
  def participants_removable_by(agents, user)
    return [] unless user
    return agents.to_a if account.manageable_by?(user)

    owned_homes = {}
    agents.select do |agent|
      next false if agent.account_id == account_id

      owned_homes.fetch(agent.account_id) { owned_homes[agent.account_id] = agent.account.owned_by?(user) }
    end
  end

  # Requests belong to a particular stay in the room, not just a resident.
  # Rejoining must not revive jobs, retries or handoffs from an earlier stay.
  def agent_seated_for_request?(agent_id, requested_at)
    seats = chat_agents.where(agent_id: agent_id)
    seats = seats.where("created_at <= ?", requested_at) if requested_at
    seats.exists?
  end

  # Returns false, changing nothing, when the seat is already gone (a
  # concurrent removal won the lock first).
  def remove_participant!(agent, by:)
    with_lock do
      raise Account::NotAuthorized unless participant_removable_by?(agent, by)

      seat = chat_agents.find_by(agent: agent)
      next false unless seat
      raise Chat::AlreadyResponding, "#{agent.name} is already responding; try again when they are idle" if agent_response_active?(agent)

      # reserve! holds this same chat lock. Either it wins and removal refuses,
      # or removal wins and that request can no longer reserve this seat.
      seat.destroy!
      PendingWake.open.where(chat: self, agent: agent).find_each { |wake| wake.drop!("not_in_room") }
      MessageHandoff.where(chat: self, recipient_agent: agent).open_requests.find_each do |handoff|
        handoff.update!(status: "blocked", reason: "not_in_room")
      end
      messages.create!(role: "user", content: "[System Notice] #{agent.name} has left the conversation.")
      yield if block_given?
      true
    end
  end

end
