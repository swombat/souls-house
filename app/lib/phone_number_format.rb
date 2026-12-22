# Phone numbers as people type them, to E.164 (+34600111222). The country code
# is required: guessing one would ring a stranger.
module PhoneNumberFormat

  E164 = /\A\+[1-9]\d{7,14}\z/
  HELP = "Write the number with its country code, like +34 600 111 222.".freeze

  # => "+34600111222", or nil
  def self.normalize(text)
    compact = text.to_s.strip.gsub(/\(0\)/, "").gsub(/[\s().\- ‐-―]/, "").sub(/\A00/, "+")
    compact if E164.match?(compact)
  end

end
