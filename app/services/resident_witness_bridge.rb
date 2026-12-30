require "open3"

class ResidentWitnessBridge

  CALENDARS = %w[
    https://alice.btc.calendar.opentimestamps.org
    https://bob.btc.calendar.opentimestamps.org
  ].freeze

  class Error < StandardError; end
  # The calendar's side, or the network: worth trying again in an hour.
  class Unavailable < Error; end
  # Our side: a request or saved receipt the bridge won't accept, or a bridge
  # that doesn't run. The same call will fail the same way every time (#1435).
  class Rejected < Error; end

  # What /usr/bin/timeout exits with when it had to stop the bridge.
  TIMED_OUT = [ 124, 137 ].freeze

  def self.call(request)
    script = Rails.root.join("agent-runtime/resident_witness_bridge.py")
    python = ENV.fetch("RESIDENT_WITNESS_PYTHON", "/opt/resident-witness/bin/python3")
    # Absolute executables and an empty inherited environment: neither Rails
    # credentials nor resident tokens belong at the calendar boundary.
    output, _, status = Open3.capture3(
      {}, "/usr/bin/timeout", "--kill-after=2s", "30s", python, "-E", script.to_s,
      stdin_data: JSON.generate(request), unsetenv_others: true
    )
    # A SIGKILL from --kill-after can also take timeout itself (no exit status).
    # Any other signal is the bridge crashing: timeout dies of the same one.
    killed = status.termsig == Signal.list["KILL"]
    raise Unavailable, "witness bridge timed out" if killed || TIMED_OUT.include?(status.exitstatus)

    # The bridge names its own failure on stdout. The exit status can't tell
    # them apart: both are 2, and so is Python failing to find the script.
    result = JSON.parse(output)
    return result if status.success?
    raise Unavailable, "calendar unavailable" if result.is_a?(Hash) && result["error"] == "calendar_unavailable"

    raise Rejected, "witness bridge rejected the exchange"
  rescue JSON::ParserError, SystemCallError
    raise Rejected, "witness bridge did not run", cause: nil
  end

end
