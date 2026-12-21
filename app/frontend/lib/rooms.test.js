import { describe, expect, it } from 'vitest';
import {
  ALL,
  MAIN,
  destinations,
  quietRoomIds,
  quietRoomsLabel,
  roomName,
  roomsPath,
  shownViews,
  views,
  waitingIn,
  workingIn,
} from './rooms';

const rooms = [
  { id: 'abc', name: 'Life' },
  { id: 'def', name: 'Dev' },
];

describe('rooms', () => {
  it('offers Main and the rooms as destinations, never All chats', () => {
    expect(destinations(rooms).map((room) => room.id)).toEqual([MAIN, 'abc', 'def']);
  });

  it('never offers an archived room as a destination, but still names it', () => {
    const withArchived = [...rooms, { id: 'old', name: 'Application', archived: true }];
    expect(destinations(withArchived).map((room) => room.id)).toEqual([MAIN, 'abc', 'def']);
    expect(roomName('old', withArchived)).toBe('Application (archived)');
  });

  it('adds All chats as a view only', () => {
    expect(views(rooms).at(-1)).toEqual({ id: ALL, name: 'All chats' });
  });

  it('names the current selection, falling back to Main for an unknown room', () => {
    expect(roomName('abc', rooms)).toBe('Life');
    expect(roomName(ALL, rooms)).toBe('All chats');
    expect(roomName('gone', rooms)).toBe('Main');
  });

  it('uses the account name for Main when it has one', () => {
    expect(destinations(rooms, 'General')[0]).toEqual({ id: MAIN, name: 'General' });
    expect(views(rooms, 'General')[0].name).toBe('General');
    expect(roomName(MAIN, rooms, 'General')).toBe('General');
    expect(roomName(MAIN, rooms, null)).toBe('Main');
  });

  it('reads waiting counts from reply attention', () => {
    expect(waitingIn('abc', { rooms: { abc: 2 } })).toBe(2);
    expect(waitingIn('def', { rooms: {} })).toBe(0);
    expect(waitingIn(MAIN, undefined)).toBe(0);
  });

  it('reads working residents from room activity, with All chats spanning rooms', () => {
    const activity = { rooms: { abc: [{ id: 'm', name: 'Mira', colour: 'violet' }] }, all: [{ id: 'l' }, { id: 'm' }] };
    expect(workingIn('abc', activity).map((a) => a.id)).toEqual(['m']);
    expect(workingIn('def', activity)).toEqual([]);
    expect(workingIn(ALL, activity).map((a) => a.id)).toEqual(['l', 'm']);
    expect(workingIn(MAIN, undefined)).toEqual([]);
  });

  it('builds the room selection path', () => {
    expect(roomsPath('acc', 'all')).toBe('/accounts/acc/chats?room=all');
  });

  it('leaves out no room while the account does not hide quiet rooms', () => {
    expect(quietRoomIds(rooms, { pins: null, attention: { rooms: {} }, current: MAIN })).toEqual([]);
    expect(shownViews(rooms, 'Main', { pins: undefined }).map((r) => r.id)).toEqual([MAIN, 'abc', 'def', ALL]);
  });

  it('hides a room with nothing pinned and nothing waiting on you, never Main, All chats or the current room', () => {
    const more = [...rooms, { id: 'ghi', name: 'Garden' }, { id: 'old', name: 'Old', archived: true }];
    const flags = { pins: { def: 1 }, attention: { rooms: { ghi: 2 } }, current: MAIN };
    expect(quietRoomIds(more, flags)).toEqual(['abc']);
    expect(shownViews(more, 'Main', flags).map((r) => r.id)).toEqual([MAIN, 'def', 'ghi', ALL]);
    expect(quietRoomIds(more, { ...flags, current: 'abc' })).toEqual([]);
  });

  it('names the quiet rooms line', () => {
    expect(quietRoomsLabel(1)).toBe('1 quiet room');
    expect(quietRoomsLabel(3)).toBe('3 quiet rooms');
  });
});
