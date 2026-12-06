# What the room (or direct Telegram) is told when a resident's subscription
# OAuth sign-in has expired (#844): either on the first run that fails with
# auth_expired, or when a subsequent message in a 1:1 room is skipped because
# the connection is already marked expired.
#
# Posted as a plain role="system" platform line with no Settings link, because
# notice_link is serialized without a viewer check and reconnect is owner-only.
class ProviderAuthExpiredNotice

  def self.text(agent:)
    "#{agent.name} couldn't respond: its provider sign-in has expired. " \
      "An owner of #{agent.name}'s account can reconnect the sign-in in the resident's Settings."
  end

  # Posts one system notice in chat for this resident unless the same notice is
  # already standing in the room with no intervening reply or completed run from
  # this resident. Returns the created Message, or nil when suppressed.
  def self.post!(chat:, agent:)
    content = text(agent: agent)
    chat.with_lock do
      next if already_posted?(chat: chat, agent: agent, content: content)

      notice = chat.messages.create(role: "system", content: content)
      unless notice.persisted?
        raise ActiveRecord::RecordInvalid, notice unless notice.errors.details[:base].map { |e| e[:error] } == [ :duplicate_message ] &&
          notice.errors.attribute_names == [ :base ]

        next nil
      end
      notice
    end
  end

  def self.already_posted?(chat:, agent:, content:)
    last_notice = chat.messages.kept.where(role: "system", content: content).reorder(id: :desc).first
    return false unless last_notice

    latest_expiry = AuditLog
      .where(action: Agent::PROVIDER_EXPIRED, auditable: agent)
      .reorder(created_at: :desc, id: :desc)
      .first
    return false if latest_expiry && latest_expiry.created_at > last_notice.created_at

    replied_since = chat.messages.kept
      .where(role: "assistant", agent_id: agent.id)
      .where("id > ?", last_notice.id)
      .exists?
    return false if replied_since

    completed_since = AgentRuntimeInteraction
      .where(chat_id: chat.id, agent_id: agent.id, execution_state: "completed")
      .where("finished_at > ?", last_notice.created_at)
      .exists?
    !completed_since
  end
  private_class_method :already_posted?

end
