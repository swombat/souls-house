require "test_helper"
require "support/query_shape"
require "support/telegram_comms_helpers"

# A connector's checkpoint names every synced chat of a connection at once (a
# hundred or more, every five minutes). Applying it costs the same number of
# queries however many chats it names: it ran four for each chat until 30
# December 2026 (docs/code-health.md).
#
# What is stored is checked too, so that not writing a chat cannot pass as
# needing fewer queries.
class CommsCheckpointQueriesTest < ActiveSupport::TestCase

  include QueryShape
  include TelegramCommsHelpers

  # Two, not one: `IN (?)` with one value and with several are one shape here,
  # but one chat would not show a query that runs once per chat after the first.
  SHORT = 2
  LONG = 12

  setup do
    @connection = telegram_connection(account: accounts(:personal_account), user: users(:user_1))
  end

  test "a checkpoint for many chats runs the same queries as one for two" do
    chats = Array.new(SHORT + LONG) { |index| @connection.comms_chats.create!(provider_chat_id: "user:#{index}", sync_state: { "synced" => true }) }
    short, long = chats.first(SHORT), chats.last(LONG)

    short_shapes = query_shapes { checkpoint!(short.map { |chat| [ chat, "2026-10-12T10:00:00.482Z" ] }) }
    long_shapes = query_shapes { checkpoint!(long.map { |chat| [ chat, "2026-10-12T10:00:00.482Z" ] }) }

    assert_same_query_shapes short_shapes, long_shapes
    assert_equal 1, long_shapes.keys.grep(/\AUPDATE "comms_chats"/).sum { |shape| long_shapes[shape] }, "every chat moved, in one write"
    assert_equal [ { "synced" => true, "synced_through" => "2026-10-12T10:00:00Z" } ], chats.map { |chat| chat.reload.sync_state }.uniq
  end

  test "a checkpoint that moves nothing writes no chat, for two chats or many" do
    chats = Array.new(SHORT + LONG) { |index| @connection.comms_chats.create!(provider_chat_id: "user:#{index}", sync_state: { "synced_through" => "2026-10-12T10:00:00Z" }) }

    # The connector sends milliseconds and Rails stores seconds: the same
    # time again, and an earlier one.
    short_shapes = query_shapes { checkpoint!(chats.first(SHORT).map { |chat| [ chat, "2026-10-12T10:00:00.482Z" ] }) }
    long_shapes = query_shapes { checkpoint!(chats.last(LONG).map { |chat| [ chat, "2026-10-12T10:00:00.482Z" ] }) }
    earlier = query_shapes { checkpoint!(chats.last(LONG).map { |chat| [ chat, "2026-10-12T09:00:00.000Z" ] }) }

    assert_same_query_shapes short_shapes, long_shapes
    assert_same_query_shapes long_shapes, earlier
    assert_empty long_shapes.keys.grep(/\AUPDATE "comms_chats"/)
    assert_equal [ "2026-10-12T10:00:00Z" ], chats.map { |chat| chat.reload.sync_state["synced_through"] }.uniq
  end

  test "each chat gets its own time, only forward, and the rest of its sync state is kept" do
    behind = @connection.comms_chats.create!(provider_chat_id: "user:1", sync_state: { "synced" => true, "synced_through" => "2026-10-12T09:00:00Z", "topics" => "unsupported" })
    ahead = @connection.comms_chats.create!(provider_chat_id: "user:2", sync_state: { "synced_through" => "2026-10-12T12:00:00Z" }, updated_at: 1.day.ago)
    fresh = @connection.comms_chats.create!(provider_chat_id: "user:3")
    twice = @connection.comms_chats.create!(provider_chat_id: "user:4")
    other = telegram_connection(account: accounts(:personal_account), user: users(:user_1))
    elsewhere = other.comms_chats.create!(provider_chat_id: "user:1")

    checkpoint!([
      [ behind, "2026-10-12T10:00:00Z" ], [ ahead, "2026-10-12T10:00:00Z" ], [ fresh, "2026-10-12T11:00:00+01:00" ],
      [ twice, "2026-10-12T11:00:00Z" ], [ twice, "2026-10-12T10:30:00Z" ]
    ], unknown: { "provider_chat_id" => "user:404", "synced_through" => "not a time" })

    assert_equal({ "synced" => true, "synced_through" => "2026-10-12T10:00:00Z", "topics" => "unsupported" }, behind.reload.sync_state)
    assert_equal "2026-10-12T12:00:00Z", ahead.reload.sync_state["synced_through"]
    assert_operator ahead.updated_at, :<, 1.hour.ago, "a chat whose checkpoint did not move is not written"
    assert_equal({ "synced_through" => "2026-10-12T10:00:00Z" }, fresh.reload.sync_state)
    assert_operator fresh.updated_at, :>, 1.minute.ago
    assert_equal "2026-10-12T11:00:00Z", twice.reload.sync_state["synced_through"]
    assert_equal({}, elsewhere.reload.sync_state, "another connection's chat with the same id is not touched")
  end

  test "a time that cannot be read refuses the whole checkpoint" do
    first = @connection.comms_chats.create!(provider_chat_id: "user:1")
    second = @connection.comms_chats.create!(provider_chat_id: "user:2")

    error = assert_raises(CommsEvents::Refused) { checkpoint!([ [ first, "2026-10-12T10:00:00Z" ], [ second, "yesterday" ] ]) }

    assert_equal :bad_checkpoint, error.code
    assert_equal({}, first.reload.sync_state)
    assert_equal 0, @connection.comms_request_nonces.count
  end

  test "a chat with no time to write is not written" do
    chat = @connection.comms_chats.create!(provider_chat_id: "user:1")
    chat.sync_state = { "synced" => false }

    CommsChat.save_synced_through!([ chat ])

    assert_equal({}, chat.reload.sync_state)
  end

  test "a stored chat that is no longer valid refuses the whole checkpoint, as saving it did" do
    first = @connection.comms_chats.create!(provider_chat_id: "user:1")
    second = @connection.comms_chats.create!(provider_chat_id: "user:2")
    second.update_column(:kind, "obsolete")

    assert_raises(ActiveRecord::RecordInvalid) do
      checkpoint!([ [ first, "2026-10-12T10:00:00Z" ], [ second, "2026-10-12T10:00:00Z" ], [ first, "yesterday" ] ])
    end

    assert_equal({}, first.reload.sync_state)
    assert_equal({}, second.reload.sync_state)
    assert_equal 0, @connection.comms_request_nonces.count
  end

  test "an invalid chat whose checkpoint does not move is left alone" do
    stale = @connection.comms_chats.create!(provider_chat_id: "user:1", sync_state: { "synced_through" => "2026-10-12T12:00:00Z" })
    stale.update_column(:kind, "obsolete")

    checkpoint!([ [ stale, "2026-10-12T10:00:00Z" ] ])

    assert_equal "2026-10-12T12:00:00Z", stale.reload.sync_state["synced_through"]
  end

  private

  def checkpoint!(pairs, unknown: nil)
    chats = pairs.map { |chat, through| { "provider_chat_id" => chat.provider_chat_id, "synced_through" => through } }
    chats << unknown if unknown
    CommsEvents.receive!(@connection, { "type" => "sync.checkpoint", "chats" => chats }, nonce: SecureRandom.hex(16))
  end

end
