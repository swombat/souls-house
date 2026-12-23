# One conversation a resident wrote in that has been closed since: given a tag
# that hides it from the list ("done"), or archived. A closing wakes nobody,
# so a person's "thank you" just before it was read by no one (Daniel, YyyPwY).
# The resident's next conversation run in the same account carries the slip
# instead (ClosedConversationSlipRenderer).
#
# There is one row per conversation and resident, written in the transaction
# that closes it. runtime_interaction is the run carrying it. The slip is
# spent once that run has reached the runtime and ended ok, the test
# Chat#agent_transcript_cursor uses; a run that failed or never started frees
# it. So a slip can be shown twice, but isn't lost with a failed run.
#
# The words themselves are read when the slip is claimed, not stored here:
# what a person posted after the last thing the resident read or wrote there.
class ClosedConversationSlip < ApplicationRecord

  # Older than this, a slip is no longer news.
  SHELF_LIFE = 30.days
  # Conversations with unread words per run, latest closed first; the rest
  # wait for the next run. Those closed without any are all taken at once, since only
  # their titles are given (Reed, jNzbMj).
  WITH_WORDS_LIMIT = 8

  belongs_to :chat
  belongs_to :agent
  belongs_to :runtime_interaction, class_name: "AgentRuntimeInteraction", optional: true

  # Conversations that are closed now; a reopened one has nothing to report.
  scope :still_closed, -> {
    joins(:chat).left_joins(chat: :visual_tag).merge(Chat.kept)
      .where("chats.archived_at IS NOT NULL OR visual_tags.hides_from_list")
  }
  scope :still_seated, -> {
    where("EXISTS (SELECT 1 FROM chat_agents ca WHERE ca.chat_id = closed_conversation_slips.chat_id " \
      "AND ca.agent_id = closed_conversation_slips.agent_id)")
  }

  # Called where a conversation goes from open to closed, inside that
  # transaction. Closing it again after a reopening starts the row afresh.
  def self.note!(chat:, by:)
    writers = chat.messages.kept.where.not(agent_id: nil).reorder(nil).distinct.pluck(:agent_id)
    # A visitor's home runs it; the wakes it collects carry no prompt of ours.
    writers = chat.agents.where(id: writers).where.not(runtime: "visiting").pluck(:id)
    return if writers.empty?

    now = Time.current
    upsert_all(
      writers.sort.map { |agent_id|
        { chat_id: chat.id, agent_id: agent_id, runtime_interaction_id: nil, closed_by_person: by.is_a?(User), closed_at: now }
      },
      unique_by: %i[chat_id agent_id]
    )
  end

  # The slips this run carries, taken so that no other run of the resident's
  # carries them too. Asking again for the same run (its paid fallback, #690)
  # gives them again.
  def self.claim!(interaction:, chat:)
    agent = interaction.agent
    with_words = []
    without_words = []
    transaction do
      claimable_by(interaction).where(agent: agent, closed_at: SHELF_LIFE.ago..)
        .still_closed.still_seated.where(chats: { account_id: chat.account_id })
        .order(closed_at: :desc, id: :desc).lock("FOR UPDATE OF closed_conversation_slips SKIP LOCKED").each do |slip|
        # This run is in the closed conversation and reads it in full.
        next slip.update!(runtime_interaction: interaction) if slip.chat_id == chat.id
        next unless slip.may_be_told_in?(chat)

        if slip.unread_words.any?
          with_words << slip if with_words.size < WITH_WORDS_LIMIT
        elsif slip.closed_by_person?
          without_words << slip
        else
          # A resident tidied it away and no one said anything unread.
          slip.destroy!
        end
      end
      (with_words + without_words).each { |slip| slip.update!(runtime_interaction: interaction) }
    end
    with_words + without_words
  end

  # Free, carried by this same run, or left by a run that didn't deliver it.
  def self.claimable_by(interaction)
    runs = AgentRuntimeInteraction.where("agent_runtime_interactions.id = closed_conversation_slips.runtime_interaction_id")
    holding = runs.active.or(runs.where(transport_status: 200...300, runtime_status: "ok"))
    where(runtime_interaction_id: [ nil, interaction.id ]).or(where.not(holding.arel.exists))
  end
  private_class_method :claimable_by

  # A private conversation is mentioned only where everyone, person or
  # resident, was in it too: a run's output can be read by others in the
  # room's account, and the resident may repeat what it was told. Anywhere
  # else the slip waits, unmentioned.
  def may_be_told_in?(room)
    return true unless chat.private?
    return false unless room.private?

    (room.chat_participants.pluck(:user_id) - chat.chat_participants.pluck(:user_id)).empty? &&
      (room.agents.ids - chat.agents.ids).empty?
  end

  # What people posted there that the resident has neither been shown nor
  # answered, oldest first.
  def unread_words
    @unread_words ||= begin
      seen = [ chat.agent_transcript_cursor(agent), chat.messages.where(agent_id: agent_id).maximum(:id) ].compact.max
      chat.messages.kept.where(role: "user", agent_id: nil, companion_device_id: nil).where.not(user_id: nil)
        .where("messages.id > ?", seen.to_i).includes(:user).with_attached_attachments.reorder(:id).to_a
    end
  end

end
