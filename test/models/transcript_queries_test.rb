require "test_helper"
require "support/query_shape"

# A transcript costs the same number of queries however long the conversation
# is. Three readers build one: the conversation API, the context a resident's
# turn is given, and the context a persistent session is given since its last
# turn. Each is read here over a short and a long conversation with the same
# mix of rows (a real scheduled opening, then a different person each round
# with an attached file and a resident's reply with a handoff), and must run
# the same queries both times. A different person each round, because one
# person's profile is read once however often they speak, and a query per
# speaker would hide behind that.
#
# What comes back is checked too, so that leaving something out of the
# transcript cannot pass as needing fewer queries.
class TranscriptQueriesTest < ActiveSupport::TestCase

  include QueryShape

  # Two, not one: Rails preloads a single row with `id = ?` and several with
  # `id IN (...)`, which would read as a difference in shape.
  SHORT = 2
  LONG = 12

  setup do
    @user = users(:user_1)
    @account = Account.create!(name: "Transcript shape #{SecureRandom.hex(4)}", account_type: "team")
    @account.memberships.create!(user: @user, role: "owner", confirmed_at: Time.current)
    @resident = @account.agents.create!(name: "First resident", runtime: "external", model_id: "anthropic/claude-opus-5.5")
    @sibling = @account.agents.create!(name: "Second resident", runtime: "external", model_id: "anthropic/claude-opus-5.5")
    @rhythm = Rhythm.create!(account: @account, creator: @user, agents: [ @resident, @sibling ], title: "Shape rhythm",
      opening: "What came in?", cadence: "daily", time_of_day: "09:00", timezone: "UTC")
  end

  test "the conversation API's transcript" do
    short, long = conversation(SHORT), conversation(LONG)

    short_shapes = query_shapes { @short_transcript = Chat.find(short.id).transcript_for_api }
    long_shapes = query_shapes { @long_transcript = Chat.find(long.id).transcript_for_api }

    assert_same_query_shapes short_shapes, long_shapes
    assert_complete_api_transcript short, @short_transcript
    assert_complete_api_transcript long, @long_transcript
  end

  test "the context a resident's turn is given" do
    short, long = conversation(SHORT), conversation(LONG)

    short_shapes = query_shapes { @short_text = full_window_text(short) }
    long_shapes = query_shapes { @long_text = full_window_text(long) }

    assert_same_query_shapes short_shapes, long_shapes
    assert_complete_resident_transcript short, @short_text
    assert_complete_resident_transcript long, @long_text
  end

  test "the context a persistent session is given since its last turn" do
    short, long = conversation(SHORT), conversation(LONG)
    @resident.update!(persistent_session: true)
    [ short, long ].each { |chat| leave_cursor_before_everything(chat) }

    short_shapes = query_shapes { @short_text = delta_text(short) }
    long_shapes = query_shapes { @long_text = delta_text(long) }

    assert_same_query_shapes short_shapes, long_shapes
    assert_complete_resident_transcript short, @short_text
    assert_complete_resident_transcript long, @long_text
  end

  private

  # A real scheduled opening, then `rounds` times: a new person's message with
  # a file, and a resident's reply that hands off to the other resident.
  def conversation(rounds)
    chat = MessageDispatchJob.stub(:perform_later, ->(*) { }) do
      @rhythm.fire!(manual: true, request_key: SecureRandom.uuid).occurrence.chat
    end
    rounds.times do |round|
      person = User.create!(email_address: "shape-#{SecureRandom.hex(6)}@example.com", password: "password123")
      said = chat.messages.create!(role: "user", user: person, content: "Person #{round}")
      said.attachments.attach(io: StringIO.new("bytes #{round}"), filename: "note-#{round}.txt", content_type: "text/plain")
      reply = chat.messages.create!(role: "assistant", agent: @resident, content: "Resident #{round}")
      MessageHandoff.create!(message: reply, chat: chat, requester_agent: @resident, recipient_agent: @sibling, source: "tag")
    end
    chat
  end

  def full_window_text(chat)
    ExternalAgentResponseRequest.new(agent: @resident, chat: Chat.find(chat.id)).send(:request_text)
  end

  def delta_text(chat)
    ExternalAgentResponseRequest.new(agent: @resident, chat: Chat.find(chat.id)).send(:request_delta_text)
  end

  def leave_cursor_before_everything(chat)
    AgentRuntimeInteraction.create!(
      agent: @resident, chat: chat, trigger_kind: "conversation", session_id: "s-#{chat.id}",
      requested_by: "test", started_at: 1.minute.ago, last_included_message_id: chat.messages.minimum(:id) - 1,
      chaos_session_id: "chaos-#{chat.id}", transport_status: 200, runtime_status: "ok"
    )
  end

  def assert_complete_api_transcript(chat, transcript)
    messages = chat.messages.kept.order(:created_at).to_a
    assert_equal messages.map(&:to_param), transcript.map { |row| row[:id] }

    opening, *replies = transcript
    assert_equal "Shape rhythm", opening[:rhythm_provenance][:title]
    assert_equal Rails.application.routes.url_helpers.account_rhythm_path(@account, @rhythm), opening[:rhythm_provenance][:rhythm_url]
    assert replies.all? { |row| row[:rhythm_provenance].nil? }, "only the opening carries a rhythm's provenance"

    people, residents = replies.partition { |row| row[:role] == "user" }
    assert people.all? { |row| row[:attachments].map { |file| file[:filename] } == [ "note-#{row[:content].split.last}.txt" ] }
    assert residents.all? { |row| row[:handoffs].map { |receipt| receipt[:recipient_id] } == [ @sibling.to_param ] }
    assert_equal [ @resident.name ], residents.map { |row| row[:author] }.uniq
  end

  def assert_complete_resident_transcript(chat, text)
    messages = chat.messages.kept.order(:created_at).to_a
    messages.each { |message| assert_includes text, "[#{message.to_param}" }
    assert_equal 1, text.scan("[Scheduled rhythm opening: \"Shape rhythm\"").size
    assert_equal messages.count { |message| message.attachments.attached? }, text.scan(/note-\d+\.txt/).uniq.size
  end

end
