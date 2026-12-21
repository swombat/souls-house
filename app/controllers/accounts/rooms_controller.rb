class Accounts::RoomsController < ApplicationController

  before_action :require_account_manager!, except: :index

  def index
    counts = visible_chats.kept.group(:room_id).count
    render inertia: "accounts/rooms", props: {
      account: current_account.as_json,
      can_manage: current_account.manageable_by?(Current.user),
      hide_quiet_rooms: current_account.hide_quiet_rooms?,
      main_count: counts.fetch(nil, 0),
      main_room: -> { current_account.main_room_json },
      rooms: -> { current_account.rooms.map(&:directory_json) },
      room_counts: counts.except(nil).transform_keys { |id| Room.encode_id(id) },
      resident_room_id: current_account.resident_room&.to_param,
      model_residents: -> { current_account.model_residents_json },
      room_model_defaults: -> { current_account.room_model_defaults.includes(:room, :agent).map(&:as_json) }
    }
  end

  def create
    room = current_account.rooms.create!(room_params)
    audit(:create_room, room)
    redirect_to account_rooms_path(current_account), notice: "Room added"
  rescue ActiveRecord::RecordInvalid => error
    redirect_validation_errors(error.record)
  end

  def update
    room = Room.resolve_for(current_account, params[:id])
    if params[:direction].in?(%w[up down])
      room.move!(params[:direction] == "up" ? -1 : 1)
    elsif params.key?(:archived)
      archive = ActiveModel::Type::Boolean.new.cast(params[:archived])
      archive ? room.archive! : room.unarchive!
      audit(archive ? :archive_room : :unarchive_room, room)
      redirect_to account_rooms_path(current_account),
        notice: archive ? "#{room.name} archived; its conversations are still there" : "#{room.name} is active again"
      return
    else
      room.update!(room_params)
      audit_with_changes(:update_room, room)
    end
    redirect_to account_rooms_path(current_account)
  rescue ActiveRecord::RecordInvalid => error
    redirect_validation_errors(error.record)
  end

  def destroy
    room = Room.resolve_for(current_account, params[:id])
    moved = room.chats.count
    room.destroy!
    audit(:destroy_room, room)
    redirect_to account_rooms_path(current_account),
      notice: "#{room.name} removed; #{helpers.pluralize(moved, 'conversation')} moved to #{current_account.main_room_label}"
  end

  private

  def room_params
    params.require(:room).permit(:name, :description)
  end

  def redirect_validation_errors(room)
    redirect_to account_rooms_path(current_account), inertia: { errors: room.errors.to_hash }
  end

end
