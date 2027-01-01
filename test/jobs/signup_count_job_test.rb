require "test_helper"
require "webmock/minitest"

class SignupCountJobTest < ActiveJob::TestCase

  URL = "https://counts.example.test/e/"
  SETTINGS = { ingest_url: URL, write_token: "writer", project_token: "project" }.freeze

  test "the wire format only includes the appropriate fixed property and never profiles a person" do
    SignupCountJob.stub(:configuration, SETTINGS) do
      samples = {
        "home_view" => {},
        "signup_arrival" => { door: "home-bottom" },
        "signup_requested" => { requested_week: "2026-12-28" },
        "signup_confirmed" => { requested_week: "2026-12-28" },
        "signup_completed" => { requested_week: "2026-12-28" }
      }
      samples.each do |event, properties|
        body = { api_key: "project", event:, distinct_id: "house", properties: properties.merge("$process_person_profile" => false) }
        post = stub_request(:post, URL).with(body: body.to_json,
          headers: { "Authorization" => "Bearer writer", "Content-Type" => "application/json" })
          .to_return(status: 200, body: '{"status":"Ok"}')
        SignupCountJob.perform_now(event, door: "home-bottom", week: "2026-12-28")
        assert_requested post, times: 1
      end
    end
  end

  test "missing credentials and invalid events or properties cannot reach the writer" do
    SETTINGS.each_key do |key|
      SignupCountJob.stub(:configuration, SETTINGS.except(key)) { SignupCountJob.perform_now("home_view") }
    end
    SignupCountJob.stub(:configuration, SETTINGS) do
      SignupCountJob.perform_now("other")
      SignupCountJob.perform_now("signup_arrival", door: "private@example.org")
      SignupCountJob.perform_now("signup_completed", week: "2027-01-01")
      SignupCountJob.perform_now("signup_requested", week: "private")
    end
    assert_not_requested :post, URL
  end

  test "no redirects, retries or exception text on failure" do
    post = stub_request(:post, URL).to_return(status: 307, headers: { "Location" => "https://elsewhere.example.org/" })
      .then.to_timeout.then.to_raise(IOError.new("sensitive")).then.to_return(status: 401)
    warnings = []
    Rails.logger.stub(:warn, ->(text) { warnings << text }) do
      SignupCountJob.stub(:configuration, SETTINGS) { 4.times { SignupCountJob.perform_now("home_view") } }
    end
    assert_requested post, times: 4
    assert_not_requested :post, "https://elsewhere.example.org/"
    assert_equal 4, warnings.size
    assert_not_includes warnings.join, "sensitive"
  end

end
