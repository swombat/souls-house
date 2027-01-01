require "net/http"

class SignupCountJob < ApplicationJob

  queue_as :background

  def self.configuration
    Rails.application.credentials.bloodstat
  end

  def self.configured?
    settings = configuration
    settings && %i[ingest_url write_token project_token].all? { |key| settings[key].present? }
  end

  # Best effort. An ambiguous timeout may already have counted; don't retry.
  def perform(event, door: nil, week: nil)
    return unless self.class.configured?

    properties = properties_for(event, door, week)
    return unless properties

    settings = self.class.configuration
    body = { api_key: settings[:project_token], event:, distinct_id: "house",
             properties: properties.merge("$process_person_profile" => false) }
    deliver(settings, body)
  rescue StandardError
    Rails.logger.warn("Signup count delivery failed")
  end

  private

  def properties_for(event, door, week)
    case event
    when "home_view" then {}
    when "signup_arrival" then { door: } if SignupCounts::DOORS.include?(door)
    when "signup_requested", "signup_confirmed", "signup_completed"
      { requested_week: week } if week.is_a?(String) && week.match?(/\A\d{4}-\d\d-\d\d\z/) && Date.iso8601(week).monday?
    end
  end

  def deliver(settings, body)
    uri = URI(settings.fetch(:ingest_url))
    http = Net::HTTP.new(uri.host, uri.port, nil)
    http.use_ssl = uri.scheme == "https"
    http.open_timeout = http.read_timeout = http.write_timeout = 1
    http.max_retries = 0
    response = http.post(uri.request_uri, body.to_json,
      "Authorization" => "Bearer #{settings.fetch(:write_token)}", "Content-Type" => "application/json")
    Rails.logger.warn("Signup count rejected") unless response.code == "200" && JSON.parse(response.body)["status"] == "Ok"
  end

end
