require "test_helper"

class RoomPinsTest < ActiveSupport::TestCase

  setup do
    @lume = agents(:research_assistant)
    @account = @lume.account
    @account.update!(hide_quiet_rooms: true)
    @room = @account.rooms.create!(name: "Workshop")
    @quiet = @account.rooms.create!(name: "Garage")
    @on_top = @account.visual_tags.create!(label: "Now", icon: "Star", colour: "amber", pins_to_top: true)
  end

  def chat(title, room: nil, tag: nil)
    @account.chats.create!(title: title, manual_responses: true, room: room, agents: [ @lume ], visual_tag: tag)
  end

  test "the switch is off by default, and off sends nothing" do
    assert_not Account.new.hide_quiet_rooms?
    chat("Pinned", room: @room, tag: @on_top)
    @account.update!(hide_quiet_rooms: false)
    assert_nil RoomPins.summary_for(@account)
    assert_nil RoomPins.summary_for(nil)
  end

  test "counts conversations whose tag keeps them on top, per room; Main always shows, so isn't counted" do
    2.times { |i| chat("Pinned #{i}", room: @room, tag: @on_top) }
    chat("Pinned in Main", tag: @on_top)
    chat("Untagged", room: @quiet)
    chat("Plain tag", room: @quiet, tag: @account.visual_tags.create!(label: "Later", icon: "Clock", colour: "rose"))

    pins = RoomPins.summary_for(@account)
    assert_equal 2, pins[@room.to_param]
    assert_nil pins["main"]
    assert_nil pins[@quiet.to_param], "a room with no pin has no key, so the menus treat it as quiet"
  end

  test "archived and deleted conversations don't keep a room showing" do
    chat("Archived", room: @room, tag: @on_top).archive!
    chat("Deleted", room: @room, tag: @on_top).discard!

    assert_nil RoomPins.summary_for(@account)[@room.to_param]
  end

  test "a private conversation counts only for someone who can see it" do
    secret = chat("Secret", room: @room, tag: @on_top)
    secret.update_columns(private: true)

    outsider = users(:existing_user)
    assert_nil RoomPins.summary_for(@account, viewer: outsider)[@room.to_param]
    assert_nil RoomPins.summary_for(@account)[@room.to_param]

    insider = users(:regular_user)
    secret.chat_participants.create!(user: insider, source: "creator")
    assert_equal 1, RoomPins.summary_for(@account, viewer: insider)[@room.to_param]
  end

end
