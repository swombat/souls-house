require "open3"

class ResidentWitnessBridge

  CALENDARS = %w[
    https://alice.btc.calendar.opentimestamps.org
    https://bob.btc.calendar.opentimestamps.org
  ].freeze

  class Unavailable < StandardError; end

  def self.call(request)
    script = Rails.root.join("agent-runtime/resident_witness_bridge.py")
    python = ENV.fetch("RESIDENT_WITNESS_PYTHON", "/opt/resident-witness/bin/python3")
    # Absolute executables and an empty inherited environment: neither Rails
    # credentials nor resident tokens belong at the calendar boundary.
    output, _, status = Open3.capture3(
      {}, "/usr/bin/timeout", "--kill-after=2s", "30s", python, "-E", script.to_s,
      stdin_data: JSON.generate(request), unsetenv_others: true
    )
    raise Unavailable, "witness bridge did not complete" unless status.success?

    JSON.parse(output)
  rescue JSON::ParserError, SystemCallError
    raise Unavailable, "witness bridge unavailable", cause: nil
  end

end
