require "test_helper"
require "support/query_shape"

# Opening a conversation in the browser costs the same number of queries
# however many messages are on the page. Measured on the request itself, the
# way the page makes it: a full open, and the messages-only reload the page
# asks for after a change. Each round has a different person, with a name and
# an avatar, because one person's profile is read once however often they
# speak, and each round also has a pocket device's message, a reply the
# resident gave on a paid fallback, and a reply carrying a safeguard label,
# because each of those prints from a table of its own. What comes back is
# checked, so leaving something off the page cannot pass as needing fewer
# queries.
#
# Not covered: a stone referenced by a message still asks for its latest
# revision one stone at a time (Message#stones_json), and the list of
# residents beside the page costs queries per resident in the account
# (ChatsController#agents_json). The rounds here grow messages and people,
# not residents. No message here has a voice note or spoken audio attached,
# so those two preloads are not shown to work by this test.
class ChatMessageListQueriesTest < ActionDispatch::IntegrationTest

  include QueryShape

  # Two, not one: Rails preloads a single row with `id = ?` and several with
  # `id IN (...)`. Five, not more: a round is five messages and a page is
  # thirty, and a conversation longer than its page would be compared on
  # its last thirty only.
  SHORT = 2
  LONG = 5

  setup do
    @user = users(:user_1)
    @account = Account.create!(name: "Message list shape #{SecureRandom.hex(4)}", account_type: "team")
    @account.memberships.create!(user: @user, role: "owner", confirmed_at: Time.current)
    @resident = @account.agents.create!(name: "First resident", runtime: "external", model_id: "anthropic/claude-opus-5.5")
    @sibling = @account.agents.create!(name: "Second resident", runtime: "external", model_id: "anthropic/claude-opus-5.5")
    @rhythm = Rhythm.create!(account: @account, creator: @user, agents: [ @resident, @sibling ], title: "Shape rhythm",
      opening: "What came in?", cadence: "daily", time_of_day: "09:00", timezone: "UTC")
    grant = CompanionEnrollmentGrant.create!(account: @account, minting_agent: @resident, created_by_user: @user,
      name: "Pocket", device_request_id: "shape-#{SecureRandom.hex(4)}",
      policy: { "residents" => [ { "id" => @resident.obfuscated_id, "volumes" => [], "execute" => false } ] },
      expires_at: 1.hour.from_now)
    @device, = CompanionEnrollmentGrant.enroll!(grant.issue_token!(@resident), grant.device_request_id)
    post login_path, params: { email_address: @user.email_address, password: "password123" }
  end

  test "a full open of the page" do
    short, long = conversation(SHORT), conversation(LONG)

    short_shapes = query_shapes { get account_chat_path(@account, short) }
    assert_page_of short
    long_shapes = query_shapes { get account_chat_path(@account, long) }
    assert_page_of long

    assert_same_query_shapes short_shapes, long_shapes
  end

  test "the messages-only reload" do
    short, long = conversation(SHORT), conversation(LONG)

    short_shapes = query_shapes { get account_chat_path(@account, short), headers: messages_only }
    assert_page_of short
    long_shapes = query_shapes { get account_chat_path(@account, long), headers: messages_only }
    assert_page_of long

    assert_same_query_shapes short_shapes, long_shapes
  end

  private

  def messages_only
    {
      "X-Inertia" => "true", "X-Inertia-Version" => ViteRuby.digest,
      "X-Inertia-Partial-Component" => "chats/show", "X-Inertia-Partial-Data" => "messages"
    }
  end

  # A real scheduled opening, then `rounds` times: a new person, with a name
  # and an avatar, says something with a file attached; a resident replies
  # from a run and hands off to the other resident; the pocket device says
  # something; the resident answers on a paid fallback run; and the house
  # labels a reply.
  def conversation(rounds)
    chat = MessageDispatchJob.stub(:perform_later, ->(*) { }) do
      @rhythm.fire!(manual: true, request_key: SecureRandom.uuid).occurrence.chat
    end
    rounds.times do |round|
      said = chat.messages.create!(role: "user", user: person(round), content: "Person #{round}")
      said.attachments.attach(io: StringIO.new("bytes #{round}"), filename: "note-#{round}.txt", content_type: "text/plain")
      reply = chat.messages.create!(role: "assistant", agent: @resident, content: "Resident #{round}", runtime_interaction: run_for(chat, round))
      MessageHandoff.create!(message: reply, chat: chat, requester_agent: @resident, recipient_agent: @sibling, source: "tag")
      chat.messages.create!(role: "user", companion_device: @device, content: "Pocket #{round}")
      chat.messages.create!(role: "assistant", agent: @resident, content: "Fallback #{round}", paid_fallback_interaction: run_for(chat, "f#{round}"))
      chat.messages.create!(role: "assistant", agent: @resident, content: "Labelled #{round}", safeguard_detection: detection)
    end
    chat
  end

  def run_for(chat, key)
    AgentRuntimeInteraction.create!(agent: @resident, chat: chat, trigger_kind: "conversation",
      session_id: "s-#{chat.id}-#{key}", requested_by: "test", started_at: 1.minute.ago,
      transport_status: 200, runtime_status: "ok")
  end

  def detection
    SafeguardDetection.create!(agent: @resident, channel: "conversation", response_text: "A scripted response.",
      prefilter_reason: "test", classifier_verdict: "detected", classifier_reason: "test", detector_version: "test")
  end

  def person(round)
    User.create!(email_address: "shape-#{SecureRandom.hex(6)}@example.com", password: "password123").tap do |user|
      user.profile.update!(first_name: "Person", last_name: "Number#{round}")
      user.profile.avatar.attach(io: file_fixture("test_avatar.png").open, filename: "avatar-#{round}.png", content_type: "image/png")
    end
  end

  def assert_page_of(chat)
    assert_response :success
    rows = inertia_props.dig("props", "messages")
    messages = chat.messages.kept.order(:id).to_a
    assert_equal messages.map(&:to_param), rows.map { |row| row["id"] }

    opening, *replies = rows
    assert_equal "Shape rhythm", opening.dig("rhythm_provenance", "title")
    by_kind = replies.group_by { |row| row["content"].split.first }
    people, residents = by_kind.fetch("Person"), by_kind.fetch("Resident")
    assert by_kind.fetch("Pocket").all? { |row| row["author_name"] == "Pocket" }
    assert by_kind.fetch("Labelled").all? { |row| row.dig("safeguard", "detection_id").present? }
    assert_equal people.size, by_kind.fetch("Fallback").size
    assert_equal people.size, people.map { |row| row["user_name"] }.uniq.size, "each round has its own person"
    assert people.all? { |row| row["user_name"] == "Person Number#{row["content"].split.last}" }
    assert people.all? { |row| row["user_avatar_url"].present? }, "each person's avatar is on the page"
    assert people.all? { |row| row["files_json"].map { |file| file["filename"] } == [ "note-#{row["content"].split.last}.txt" ] }
    assert residents.all? { |row| row["handoff_receipts"].size == 1 }
    assert residents.all? { |row| row["runtime_interaction_id"].present? }
  end

end
