class Message::SpeechText

  # What ElevenLabs is sent, which charges by the character.
  MAX_LENGTH = 5_000
  # Phonon makes the speech in the person's browser: about a quarter of an
  # hour, held there as audio, is where a phone's memory asks for an end.
  PHONON_MAX_LENGTH = 12_000
  TRUNCATION_NOTE = "The rest is on screen."

  def initialize(content, limit: MAX_LENGTH)
    @text = content.to_s.dup
    @limit = limit
  end

  def to_s
    strip_code_blocks
    strip_inline_code
    strip_images
    strip_links
    strip_urls
    strip_stage_directions
    strip_markdown_formatting
    collapse_whitespace
    cut(@text.strip)
  end

  private

  # A message over the limit ends at the last sentence that fits and says so,
  # so a person listening knows there is more rather than hearing it stop.
  def cut(text)
    return text if text.length <= @limit

    room = @limit - TRUNCATION_NOTE.length - 2 # a space, and the … when there is no sentence end
    head = text[0, room]
    sentence = head.rindex(/[.!?](\s|\z)/)
    head = sentence && sentence > room / 3 ? head[0..sentence] : "#{head[/\A.*\s/m]&.rstrip || head}…"
    "#{head} #{TRUNCATION_NOTE}"
  end

  def strip_code_blocks
    @text.gsub!(/```[\s\S]*?```/, "I've included a code block here.")
  end

  def strip_inline_code
    @text.gsub!(/`([^`]+)`/) { $1 }
  end

  def strip_images
    @text.gsub!(/!\[[^\]]*\]\([^)]*\)/, "")
  end

  def strip_links
    @text.gsub!(/\[([^\]]*)\]\([^)]*\)/) { $1 }
  end

  def strip_urls
    @text.gsub!(%r{https?://\S+}, "")
  end

  def strip_stage_directions
    @text.gsub!(/^\s*\*[^*]+\*\s*$/m, "")
  end

  def strip_markdown_formatting
    @text.gsub!(/^\#{1,6}\s+/, "")              # headings
    @text.gsub!(/\*\*([^*]+)\*\*/) { $1 }   # bold
    @text.gsub!(/\*([^*]+)\*/) { $1 }       # italic
    @text.gsub!(/~~([^~]+)~~/) { $1 }       # strikethrough
    @text.gsub!(/^[ \t]*[-*+][ \t]+/, "")      # unordered list markers
    @text.gsub!(/^[ \t]*\d+\.[ \t]+/, "")      # ordered list markers
    @text.gsub!(/^>\s+/, "")                 # blockquotes
    @text.gsub!(/^---+$/, "")                # horizontal rules
  end

  def collapse_whitespace
    @text.gsub!(/\n{3,}/, "\n\n")
  end

end
