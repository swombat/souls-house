# The quiet wake (QuietWake): once per quiet spell, shortly before a resident's
# session in a conversation would be retired for idleness, the house resumes it
# for one turn and asks whether it wants to leave itself a note. On for every
# resident; the switch is the resident's own.
module Agent::QuietWake

  extend ActiveSupport::Concern

  ANSWERS = %w[on off].freeze

  def quiet_wake_on? = quiet_wake_off_at.nil?

  def answer_quiet_wake!(answer)
    answer = answer.to_s
    raise ArgumentError, "answer must be on or off" unless answer.in?(ANSWERS)

    update!(quiet_wake_off_at: (answer == "off" ? (quiet_wake_off_at || Time.current) : nil))
  end

  def quiet_wake_status
    { on: quiet_wake_on?, switched_off_at: quiet_wake_off_at&.iso8601 }
  end

end
