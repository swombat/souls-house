import { router } from '@inertiajs/svelte';
import { newAccountChatPath } from '@/routes';

// Rooms are where conversations live. Main is "no room"; All chats is a view
// across every room, never a place a conversation can be moved to. An account
// can rename Main; pass its name (the shared main_room_name prop).
export const MAIN = 'main';
export const ALL = 'all';

// Archived rooms keep their conversations but are never a destination.
export function destinations(rooms = [], mainName = 'Main') {
  return [
    { id: MAIN, name: mainName || 'Main' },
    ...rooms.filter((room) => !room.archived).map((room) => ({ id: room.id, name: room.name })),
  ];
}

export function views(rooms = [], mainName = 'Main') {
  return [...destinations(rooms, mainName), { id: ALL, name: 'All chats' }];
}

// The rooms the menus leave out when the account hides quiet rooms: nothing
// pinned in it (RoomPins) and nothing waiting on you there (reply attention).
// Main, All chats and the room you are in always show. pins is null while the
// account's switch is off, and then nothing is left out.
export function quietRoomIds(rooms = [], { attention, pins, current } = {}) {
  if (!pins) return [];
  return rooms
    .filter((room) => !room.archived && room.id !== current)
    .filter((room) => !(pins[room.id] > 0) && waitingIn(room.id, attention) === 0)
    .map((room) => room.id);
}

// views(), less the quiet rooms.
export function shownViews(rooms = [], mainName = 'Main', flags = {}) {
  const quiet = new Set(quietRoomIds(rooms, flags));
  return views(rooms, mainName).filter((option) => !quiet.has(option.id));
}

export function quietRoomsLabel(count) {
  return count === 1 ? '1 quiet room' : `${count} quiet rooms`;
}

export function roomName(key, rooms = [], mainName = 'Main') {
  if (key === ALL) return 'All chats';
  const room = rooms.find((room) => room.id === key);
  if (room) return room.archived ? `${room.name} (archived)` : room.name;
  return mainName || 'Main';
}

// Conversations waiting on you in a room (the reply-attention stream).
export function waitingIn(key, attention) {
  return attention?.rooms?.[key] || 0;
}

// Conversations in a room, when the account shows room totals
// (RoomChatCounts); null when it doesn't, so nothing renders.
export function chatsIn(key, counts) {
  if (!counts) return null;
  if (key === ALL) return counts.all || 0;
  return counts.rooms?.[key] || 0;
}

// Residents working in a room, newest start first (RoomActivity). The first
// one's colour is the spinner's.
export function workingIn(key, activity) {
  if (key === ALL) return activity?.all || [];
  return activity?.rooms?.[key] || [];
}

export function roomsPath(accountId, key) {
  return `/accounts/${accountId}/chats?room=${encodeURIComponent(key)}`;
}

// The new-conversation page for the room this tab is showing. Without the room
// in its URL, that page opens in whichever room any tab looked at last.
export function newChatPath(accountId, currentRoom) {
  return `${newAccountChatPath(accountId)}?room=${encodeURIComponent(currentRoom || MAIN)}`;
}

export function visitRoom(accountId, key) {
  router.visit(roomsPath(accountId, key));
}
