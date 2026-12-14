require "test_helper"
require "support/field_recording_helpers"
require "support/api_human_key_helpers"

class Api::V1::Field::GuestTranscriptsTest < ActionDispatch::IntegrationTest

  include FieldRecordingHelpers
  include ApiHumanKeyHelpers

  setup do
    Setting.instance.update!(allow_agents: true)
    @user = users(:user_1)
    @resident = agents(:research_assistant)
    @headers = resident_headers(@user, @resident)
    @host = accounts(:team_account)
    @scope = { account_id: @host.to_param }
    @recording = ready_recording(account: @host, user: @user, title: "Board call", notes: "privateterm")
    @membership = @host.guest_memberships.create!(agent: @resident, added_by: @user)
  end

  test "only ready transcripts in the requested guest account, no metadata from notes or imports" do
    pending = queued_recording(account: @host, user: @user)
    home = ready_recording(account: @resident.account, user: @user)
    get api_v1_field_recordings_path, params: @scope, headers: @headers
    assert_response :success
    items = response.parsed_body.fetch("recordings")
    assert_equal [ @recording.to_param ], items.pluck("id")
    assert_equal %w[created_at id recorded_at status title], items.first.keys.sort
    [ pending, home ].each do |other|
      get api_v1_field_recording_path(other), params: @scope, headers: @headers
      assert_response :not_found
    end
    get lines_api_v1_field_recording_path(@recording), params: @scope, headers: @headers
    assert_response :success
    assert_equal %w[hello there], response.parsed_body.fetch("lines").pluck("text")
    patch line_api_v1_field_recording_path(@recording, line: 1), headers: @headers,
      params: @scope.merge(text: "changed", was: "hello", revision: @recording.transcript_revision), as: :json
    assert_response :not_found
    assert_includes @recording.reload.transcript_text, "hello"
  end

  test "guest search matches and excerpts only spoken text and links back into the guest account" do
    get api_v1_field_search_path, params: @scope.merge(query: "privateterm"), headers: @headers
    assert_response :success
    assert_empty response.parsed_body.fetch("results")
    get api_v1_field_search_path, params: @scope.merge(query: "hello"), headers: @headers
    assert_response :success
    refute_includes response.body, "privateterm"
    hit = response.parsed_body.fetch("results").sole
    assert_equal @recording.to_param, hit.fetch("id")
    assert_not_empty hit.fetch("excerpts")
    get hit.fetch("api_path"), headers: @headers
    assert_response :success
    assert_equal @recording.transcript_text, response.parsed_body.dig("recording", "transcript_text")
    refute_includes response.body, "privateterm"
    get api_v1_field_search_path, params: @scope.merge(query: "hello", kind: "file"), headers: @headers
    assert_response :unprocessable_entity
  end

  test "switch and current membership are both required on every read" do
    @host.update!(guest_field_transcripts_enabled: false)
    assert_closed
    @host.update!(guest_field_transcripts_enabled: true)
    get api_v1_field_recording_path(@recording), params: @scope, headers: @headers
    assert_response :success
    @membership.destroy!
    assert_closed
  end

  private

  def assert_closed
    [ api_v1_field_recordings_path, api_v1_field_recording_path(@recording),
      lines_api_v1_field_recording_path(@recording), api_v1_field_search_path ].each do |path|
      get path, params: @scope.merge(query: "hello"), headers: @headers
      assert_response :not_found
    end
  end

end
