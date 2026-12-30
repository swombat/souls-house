class AllAgentsResponseJob < ApplicationJob

  def perform(chat, agent_ids, after_interaction_id: nil, wake_source_kinds: [], requested_by_user: nil, requested_by_agent: nil, requested_at: nil)
    @requested_at = requested_at || enqueued_at || Time.current
    return if agent_ids.empty? || !chat.respondable? || !chat.manual_responses?

    if after_interaction_id
      previous = chat.agent_runtime_interactions.find(after_interaction_id)
      dispatch = previous.message_dispatch
      return continue_chain(chat, agent_ids, previous) unless dispatch

      # A chain a human message started carries that request with it, and is
      # serialized against its edit and discard (#94 B, step 4b-ii).
      dispatch.with_lock do
        return unless dispatch.deliverable!

        continue_chain(chat, agent_ids, previous, dispatch)
      end
    else
      dispatch_all(chat, agent_ids, wake_source_kinds, requested_by_user, requested_by_agent)
    end
  end

  private

  # Ask all wakes every resident at once (Daniel, MYnRwY, 2026-10-07). Each
  # starts from the room as it is now, not from whoever finished first; a
  # resident who wants to read the others' answers can wait and read them.
  # A resident already responding is skipped, never woken as a second copy.
  # The person who asked goes on each reservation, so a run that comes back
  # "already running" can still be retried on their behalf (BusyRunRetryJob).
  def dispatch_all(chat, agent_ids, wake_source_kinds, requested_by_user = nil, requested_by_agent = nil)
    reserved = live_reservations?
    busy = []
    chat.agents.where(id: agent_ids).sort_by { |agent| agent_ids.index(agent.id) }.each do |agent|
      next unless chat.agent_seated_for_request?(agent.id, @requested_at)

      unless reserved
        ManualAgentResponseJob.perform_later(chat, agent, wake_source_kinds: wake_source_kinds, requested_at: @requested_at)
        next
      end
      begin
        AgentRuntimeInteraction.reserve!(agent: agent, chat: chat, enqueue: true, wake_source_kinds: wake_source_kinds,
          requested_by_user: requested_by_user, requested_by_agent: requested_by_agent, requested_at: @requested_at)
      rescue Agent::RuntimeAvailability::HeldForBackup
        # A backup began after the ask partitioned the room. Hold this one.
        hold_for_backup(chat, agent, wake_source_kinds, requested_by_user, requested_by_agent)
      rescue Agent::RuntimeAvailability::Unavailable
        # Removed/disabled residents do not hold up the others.
        next
      rescue Chat::ParticipantChanged
        next
      rescue ArgumentError
        busy << agent.name
      end
    end
    return if busy.empty?

    ActionCable.server.broadcast("Chat:#{chat.to_param}", {
      action: "error", message: "Not woken again: #{busy.to_sentence} #{busy.one? ? "is" : "are"} already responding."
    })
  end

  # With no requester there is nothing for a held wake to stand on.
  def hold_for_backup(chat, agent, wake_source_kinds, user, requester_agent)
    return unless user || requester_agent

    chat.with_lock(PendingWake::DECISION_LOCK) do
      PendingWake.queue!(chat: chat, agent: agent, user: user, requester_agent: requester_agent,
        requested_by: requester_agent&.name || ResidentFacingName.for(user), wake_source_kinds: wake_source_kinds.presence)
    end
  end

  def live_reservations?
    AgentRuntimeInteraction.live_activity_enabled? || ResidentTurn.enabled?
  end

  # Only chains started before Ask all became concurrent reach here: each
  # finishes as it began, one resident after another.

  def continue_chain(chat, agent_ids, previous, dispatch = nil)
    previous.with_lock do
      return unless previous.response_chain_ready? && previous.response_chain_agent_ids == agent_ids
      # Reserve the next run and consume the continuation in the same primary
      # DB transaction. Duplicate queue deliveries cannot start another run.
      dispatch_next(chat, agent_ids, dispatch, previous.wake_source_kinds,
        dispatch&.accepted_at || previous.response_requested_at || previous.created_at)
      previous.update!(response_chain_advanced_at: Time.current)
    end
  end

  def dispatch_next(chat, agent_ids, dispatch = nil, wake_source_kinds = [], requested_at = @requested_at)
    agent = chat.agents.find_by(id: agent_ids.first)
    agent = nil if agent && !chat.agent_seated_for_request?(agent.id, requested_at)
    if agent && live_reservations?
      begin
        AgentRuntimeInteraction.reserve!(agent: agent, chat: chat, enqueue: true,
          response_chain_agent_ids: agent_ids.drop(1), message_dispatch: dispatch, wake_source_kinds: wake_source_kinds,
          requested_at: requested_at)
        return
      rescue Agent::RuntimeAvailability::Unavailable
        # Removed/disabled residents do not stall a requested round.
        agent = nil
      rescue Chat::ParticipantChanged
        agent = nil
      rescue ArgumentError
        ActionCable.server.broadcast("Chat:#{chat.to_param}", {
          action: "error", message: "Resident chain stopped: resident is already responding or the conversation is unavailable."
        })
        return
      end
    end
    # A dispatch's chain never leaves the reserved path: skip to the next
    # resident here, keeping the link, rather than as an unlinked new job.
    return dispatch_next(chat, agent_ids.drop(1), dispatch, wake_source_kinds, requested_at) if dispatch && agent_ids.many?
    return if dispatch

    result = ManualAgentResponseJob.perform_now(chat, agent, wake_source_kinds: wake_source_kinds, requested_at: requested_at) if agent
    if result.is_a?(Hash) && (result[:status] == 0 || result[:status] == 409 || result[:execution_unconfirmed])
      ActionCable.server.broadcast("Chat:#{chat.to_param}", {
        action: "error",
        message: "Resident chain stopped: execution could not be confirmed. Remaining residents were not started."
      })
      return
    end
    remaining = agent_ids.drop(1)
    self.class.perform_later(chat, remaining, wake_source_kinds: wake_source_kinds, requested_at: requested_at) if remaining.any?
  end

end
