module Chat::Summarizable

  extend ActiveSupport::Concern

  SUMMARY_COOLDOWN = 1.hour

  def summary_stale?
    summary_generated_at.nil? || summary_generated_at < SUMMARY_COOLDOWN.ago
  end

  def transcript_for_api(after_message_id: nil, since: nil)
    scope = messages.kept.includes(:user, :agent, :safeguard_detection, { handoffs: :recipient_agent }, attachments_attachments: :blob, audio_recording_attachment: :blob)
                     .where(role: %w[user assistant])
                     .order(:created_at)
    scope = scope.where("messages.id > ?", after_message_id) if after_message_id.present?
    since_time = parse_since(since)
    scope = scope.where("messages.created_at > ?", since_time) if since_time

    scope.map { |message| format_message_for_api(message) }
  end

  private

  def parse_since(value)
    return nil if value.blank?
    Time.iso8601(value.to_s)
  rescue ArgumentError
    nil
  end

  def format_message_for_api(message)
    {
      id: message.to_param,
      role: message.role,
      content: message.content,
      rich_ui_summary: message.rich_ui_summary,
      author: api_author_name(message),
      # The resident account that wrote it, so a reader can bind an approval
      # to an account rather than a display name. Null for people and for
      # safeguard-labelled house speech (until reclaimed).
      author_agent_id: message.author_agent_id,
      timestamp: message.created_at.iso8601,
      # false while a reply is still being written; a reader that waits for
      # finished replies re-reads from before this row until it turns true.
      completed: !message.streaming? && message.completed?,
      rhythm_provenance: message.rhythm_provenance,
      attachments: message.attachments_for_api,
      # A resident's handoffs, and whether each has reached its recipient.
      handoffs: message.handoff_receipts
    }
  end

  def api_author_name(message)
    # Safeguard-labelled speech is the house's, not the resident's, until
    # reclaimed. Only this branch follows Message#author_name: a wholesale
    # switch would also rename companion-device rows.
    if message.safeguard_labelled?
      SafeguardNoticeRenderer::HOUSE_AUTHOR_NAME
    elsif message.agent.present?
      message.agent.name
    elsif message.user.present?
      message.user.full_name.presence || message.user.email_address.split("@").first
    else
      message.role.titleize
    end
  end

end
