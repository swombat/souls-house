# The prompt section telling a resident which conversations it wrote in have
# been closed, with the words it hasn't read (ClosedConversationSlip). It
# claims the slips for the run, so it is asked once per request.
class ClosedConversationSlipRenderer

  WORDS_LIMIT = 600
  TITLES_LIMIT = 12

  def self.section_for(interaction:, chat:, zone:)
    return unless interaction

    slips = ClosedConversationSlip.claim!(interaction: interaction, chat: chat)
    slips.any? ? new(slips, zone).section : nil
  end

  def initialize(slips, zone)
    @slips = slips
    @zone = zone
  end

  def section
    with_words, without_words = @slips.partition { |slip| slip.unread_words.any? }
    parts = [ <<~TEXT.strip ]
      ## Closed since you last woke

      These conversations, which you wrote in, have been closed. This is so the last words said there reach you. Read them for context only: don't reply in these conversations or answer them in this one. If something in them genuinely still needs doing, raise it in a conversation that is open.
    TEXT
    parts.concat(with_words.map { |slip| words_text(slip) })
    if without_words.any?
      parts << titles_text(without_words)
    end
    parts.join("\n\n")
  end

  private

  # The latest titles; the rest only counted, and not brought up again.
  def titles_text(slips)
    more = slips.size - TITLES_LIMIT
    titles = slips.first(TITLES_LIMIT).map { |slip| reference(slip.chat) }
    titles << "and #{more} more" if more.positive?
    "Closed with nothing new said: #{titles.join("; ")}."
  end

  def words_text(slip)
    labels = ResidentFacingName.labels_for_chat(slip.chat)
    shown = []
    room_left = WORDS_LIMIT
    # The last words matter most, so they are kept when there are too many.
    slip.unread_words.reverse_each do |message|
      break if room_left <= 0

      text = text_of(message)
      text = "…#{text.last(room_left)}" if text.length > room_left
      room_left -= text.length
      speaker = ExternalAgentResponseRequest.speaker_for(message, labels: labels)
      shown.unshift("#{speaker} [#{message.obfuscated_id} · #{time(message.created_at)}]: #{text}".gsub(/^/, "> "))
    end
    omitted = slip.unread_words.size - shown.size
    heading = "#{reference(slip.chat)}, closed #{time(slip.closed_at)}:"
    heading += " (#{omitted} earlier unread #{"message".pluralize(omitted)} not shown)" if omitted.positive?
    [ heading, *shown ].join("\n")
  end

  def text_of(message)
    text = message.content.to_s.strip
    return text unless message.attachments.attached?

    [ text.presence, "(with an attachment)" ].compact.join(" ")
  end

  def reference(chat)
    # Not to_json: Rails would write & as \u0026.
    "#{JSON.generate(chat.title_or_default.squish)} (#{chat.to_param})"
  end

  def time(value)
    value.in_time_zone(@zone).strftime("%-d %b %Y %H:%M")
  end

end
