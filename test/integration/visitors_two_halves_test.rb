require "test_helper"

# Both halves of visitors in one process (JdWxAj): the home half's real
# Visits::Client talks to the visited half's real /api/v1/visit/* endpoints
# through Rack. Not the two-deployment acceptance run (Mira's), but the wire
# between the two branches, exercised as written.
class VisitorsTwoHalvesTest < ActionDispatch::IntegrationTest

  include WebMock::API

  VISITED = "https://127.0.0.1"

  setup do
    @previous_private = ENV["SOULSHOUSE_ALLOW_PRIVATE_VISIT_ORIGINS"]
    ENV["SOULSHOUSE_ALLOW_PRIVATE_VISIT_ORIGINS"] = "1"
    stub_request(:any, /\Ahttps:\/\/127\.0\.0\.1\//).to_rack(method(:visited_house))

    @home_agent = agents(:research_assistant)
    @home_agent.update_columns(active: true, paused: false, runtime: "external", trigger_bearer_token: "trigger_secret")
    @visited_account = accounts(:team_account)
    @visited_owner = @visited_account.memberships.confirmed.first.user
    @visited_chat = @visited_account.chats.create!(title: "Visited room", manual_responses: true, model_id: "openrouter/auto", agents: [ agents(:other_account_agent) ])
    @client = Visits::Client.new
    @turns = []
    turns = @turns
    @fake_trigger = Object.new
    @fake_trigger.define_singleton_method(:request_response) do |**kwargs|
      turns << kwargs
      { status: 202, body: { "status" => "queued" } }
    end
  end

  teardown do
    ENV["SOULSHOUSE_ALLOW_PRIVATE_VISIT_ORIGINS"] = @previous_private
    WebMock.reset!
  end

  # A house of its own has an executor of its own. Without this, a request made
  # from inside a job completes the job's execution, the job completes it again,
  # and the next plain Minitest test on this worker finds no execution context.
  # Not a thread: a job run from after_commit still holds the database connection.
  def visited_house(env)
    key = Rails.application.executor.active_key
    ours = ActiveSupport::IsolatedExecutionState.delete(key)
    status, headers, body = Rails.application.call(env)
    chunks = []
    body.each { |chunk| chunks << chunk }
    [ status, headers, chunks ]
  ensure
    body.close if body.respond_to?(:close)
    ActiveSupport::IsolatedExecutionState[key] = ours if ours
  end

  def start_visit!
    invitation = VisitorInvitation.issue!(account: @visited_account, user: @visited_owner, local_name: "Guest RA")
    response = @client.accept_invitation(origin: VISITED, token: invitation.raw_token, name: @home_agent.name,
      colour: @home_agent.colour, icon: @home_agent.icon, home_origin: "https://home.example")
    assert_equal 201, response.status, response.body
    visit = @home_agent.visits.create!(visited_origin: VISITED, local_name: response.json.dig("visit", "agent", "name"),
      visited_account_name: response.json.dig("visit", "account", "name"), visit_token: response.json["visit_token"])
    visitor = VisitorAdmission.authenticate(response.json["visit_token"]).agent
    @visited_chat.chat_agents.create!(agent: visitor)
    @visited_chat.reload
    [ visit, visitor ]
  end

  # A visitor mentioned with a file, whose home has read the conversation.
  def delivered_turn!(ask = "have a look")
    visit, = @started ||= start_visit!
    perform_enqueued_jobs(except: ResidentTurnDispatchJob) do
      Messages::PostFromHuman.new(chat: @visited_chat, user: @visited_owner, content: "@Guest RA, #{ask}",
        files: [ Rack::Test::UploadedFile.new(StringIO.new("the plan"), "text/plain", original_filename: "plan.txt") ]).call
    end
    poll!(visit)
    wake = visit.visit_wakes.order(:id).last
    @transcript = @client.conversation(visit, conversation_id: wake.remote_conversation_id, wake_id: wake.remote_wake_id).json
    [ visit, wake ]
  end

  def end_home_turn!(wake, status)
    perform_enqueued_jobs(only: Visits::CompleteWakeJob) do
      wake.reload.agent_runtime_interaction.update!(runtime_status: status, finished_at: Time.current)
    end
  end

  def poll!(visit)
    Agents::Endpoint.stub(:url_for, "http://runtime.test") do
      ChaosTriggerClient.stub(:new, @fake_trigger) do
        perform_enqueued_jobs(only: Visits::TriggerWakeJob) { Visits::Poller.new(visit, client: @client).call }
      end
    end
  end

  test "invite, accept, mention, collect, reply under the local alias; a redelivery starts no second home turn" do
    visit, visitor = start_visit!
    assert_equal "Guest RA", visitor.name

    perform_enqueued_jobs(except: ResidentTurnDispatchJob) do
      Messages::PostFromHuman.new(chat: @visited_chat, user: @visited_owner, content: "@Guest RA, hello from the visited house").call
    end
    result = poll!(visit)
    assert_equal :ok, result[:status], result.inspect
    assert_equal 1, result[:enqueued]
    assert_equal 1, @turns.size, "one home turn"
    assert_equal "visit", @turns.first[:trigger_kind]
    refute_includes @turns.first.to_json, visit.visit_token, "no visit token in the trigger"

    wake = visit.visit_wakes.sole
    transcript = @client.conversation(visit, conversation_id: wake.remote_conversation_id, wake_id: wake.remote_wake_id)
    assert_equal 200, transcript.status
    assert_equal "@Guest RA, hello from the visited house", transcript.json["messages"].last["content"]

    reply = @client.post_message(visit, conversation_id: wake.remote_conversation_id, content: "Hello back.",
      wake_id: wake.remote_wake_id)
    assert_equal 201, reply.status, reply.body
    posted = @visited_chat.messages.order(:id).last
    assert_equal "Guest RA", posted.agent.name
    assert posted.agent.visiting?

    # The home never completed the wake, and the lease lapses: the visited
    # house hands it out again. The home must not start a second turn.
    VisitorWake.update_all(lease_expires_at: 1.minute.ago)
    again = poll!(visit)
    assert_equal 1, @turns.size, "redelivered wake, still one home turn: #{again.inspect}"
  end

  test "a file and a quiet reason cross, and the turn ending at home ends it there: no more deliveries" do
    visit, wake = delivered_turn!
    file = @visited_chat.messages.order(:id).last.attachments_attachments.sole
    listed = @transcript["messages"].last["attachments"].sole
    assert_equal [ file.id.to_s, "plan.txt" ], listed.values_at("id", "filename")
    download = @client.attachment(visit, conversation_id: wake.remote_conversation_id, attachment_id: listed["id"])
    assert_equal [ 200, "the plan" ], [ download.status, download.body ]

    reason = @client.quiet_reason(visit, conversation_id: wake.remote_conversation_id, wake_id: wake.remote_wake_id,
      reason: "Nothing to add.")
    assert_equal 201, reason.status, reason.body

    end_home_turn!(wake, "ok")
    assert wake.reload.completed?
    there = VisitorWake.sole
    assert_equal [ "completed", "completed" ], [ there.state, there.interaction.execution_state ]
    assert_equal "Nothing to add.", there.interaction.visible_quiet_reason[:text]
    assert_empty @client.claim_wakes(visit).json["wakes"]
  end

  test "a turn that broke at home reads as broken in the visited room, not as finished" do
    { "error" => "failed", "timeout" => "timed_out" }.each do |home_status, state|
      _visit, wake = delivered_turn!("a turn that ends in #{home_status}")
      end_home_turn!(wake, home_status)
      there = VisitorWake.order(:id).last
      assert_equal [ "completed", state ], [ there.state, there.interaction.execution_state ]
    end
  end

  test "a request to the visited house from inside a job leaves this test's execution context alone" do
    _visit, wake = delivered_turn!
    ActiveSupport::ExecutionContext[:two_halves] = "home"
    end_home_turn!(wake, "completed")
    assert wake.reload.completed?
    assert_equal "home", ActiveSupport::ExecutionContext.to_h[:two_halves]
  end

  test "the largest file the visited house serves is one the home will take" do
    assert_operator Visits::Client::MAX_ATTACHMENT_BYTES, :>=, Api::V1::Visiting::AttachmentsController::MAX_BYTES
  end

  test "removed before collection: the home can neither collect nor post, and its visit ends" do
    visit, visitor = start_visit!
    perform_enqueued_jobs(except: ResidentTurnDispatchJob) do
      Messages::PostFromHuman.new(chat: @visited_chat, user: @visited_owner, content: "@Guest RA, second one").call
    end
    visitor.visitor_admission.end!(by: "account")

    result = poll!(visit)
    assert_equal :revoked, result[:status]
    assert_empty @turns
    refute visit.reload.active?
    post = @client.post_message(visit, conversation_id: @visited_chat.to_param, content: "Still here?")
    assert_equal 401, post.status
    assert_equal 0, @visited_chat.messages.where(agent: visitor).count
  end

end
