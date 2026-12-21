# How many pinned conversations each of an account's rooms holds, for the
# room menus when the account hides quiet rooms (Account hide_quiet_rooms).
# A room shows while it has a pin here or a conversation waiting on the viewer
# (ReplyExpectation.summary_for's rooms, which every page already carries), so
# hiding adds this one grouped query and nothing per room. Pinned means the
# conversation's tag keeps it on top (the Pin, or a tag set to), counted over
# the conversations the room's list shows, as the viewer sees them (eKmnrJ).
#
#   { "main" => 1, "<room id>" => 2 }
#
# nil when the switch is off, so the menus list every room as before.
class RoomPins

  def self.summary_for(account, viewer: nil)
    return nil unless account&.hide_quiet_rooms?

    account.chats.visible_to_or_unprivate(viewer).kept.listed.active
      .joins(:visual_tag).merge(VisualTag.keeping_on_top).where(visual_tags: { hides_from_list: false })
      .group("chats.room_id").count
      .to_h { |room_id, count| [ room_id ? Room.encode_id(room_id) : "main", count ] }
  end

end
