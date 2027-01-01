class SignupCounts

  DOORS = %w[home-hero home-bottom pricing other].freeze
  AUTOMATED = /bot|crawler|spider|preview|unfurl|facebookexternalhit|slack-imgproxy|monitor|uptime|headless|curl\/|wget\/|python-requests|go-http-client/i

  def self.page(request, event)
    record do
      next unless request.get? && !request.head? && request.format.html?
      next if automated?(request)

      door = DOORS.find { |name| name == request.query_parameters["from"] } || "other" if event == "signup_arrival"
      SignupCountJob.perform_later(event, door:)
    end
  end

  def self.automated?(request)
    return true if request.user_agent.blank? || request.user_agent.match?(AUTOMATED)
    return true if request.headers["X-Inertia-Partial-Data"] || request.headers["X-Inertia-Prefetch"]

    %w[Purpose Sec-Purpose X-Moz].any? { |h| request.headers[h].to_s.match?(/prefetch|prerender/i) }
  end

  def self.record
    yield if SignupCountJob.configured?
  rescue StandardError
    Rails.logger.warn("Signup count unavailable")
  end

  def initialize(user)
    @lookup = "signup-counts/user/#{user.id}"
    @expires_at = user.created_at + 48.hours
    @week = user.created_at.utc.to_date.beginning_of_week.iso8601
  end

  def requested
    self.class.record do
      reference = SecureRandom.uuid
      next unless Rails.cache.write(@lookup, reference, expires_at: @expires_at)
      next unless Rails.cache.write([ reference, :requested ], true, expires_at: @expires_at)

      SignupCountJob.perform_later("signup_requested", week: @week)
    end
  end

  def confirmed
    advance(:requested) do |reference|
      Rails.cache.write([ reference, :confirmed ], true, expires_at: @expires_at)
      SignupCountJob.perform_later("signup_confirmed", week: @week)
    end
  end

  def completed
    advance(:confirmed) do
      Rails.cache.delete(@lookup)
      SignupCountJob.perform_later("signup_completed", week: @week)
    end
  end

  private

  # Only the request that consumes the previous step can advance. The lookup
  # expires even if the person resends the email or switches devices.
  def advance(step)
    self.class.record do
      reference = Rails.cache.read(@lookup)
      yield reference if reference && Rails.cache.delete([ reference, step ])
    end
  end

end
