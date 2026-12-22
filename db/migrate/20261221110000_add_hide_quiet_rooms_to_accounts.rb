class AddHideQuietRoomsToAccounts < ActiveRecord::Migration[8.1]

  def change
    add_column :accounts, :hide_quiet_rooms, :boolean, default: false, null: false,
      comment: "Room menus leave out rooms with nothing flagged for the viewer: no pinned conversation, nothing waiting on them"
  end

end
