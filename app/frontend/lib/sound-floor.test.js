import { get } from 'svelte/store';
import { afterEach, beforeEach, expect, test, vi } from 'vitest';
import { LINGER, createSoundFloor, takesFloor } from './sound-floor';

beforeEach(() => vi.useFakeTimers());
afterEach(() => vi.useRealTimers());

test('taking the floor pauses whoever had it, and it stays held across the change', () => {
  const floor = createSoundFloor();
  const seen = [];
  floor.held.subscribe((held) => seen.push(held));
  const pauseA = vi.fn(() => floor.release('a')); // as a real player does when paused
  const pauseB = vi.fn();
  floor.take('a', pauseA);
  floor.take('b', pauseB);
  expect(pauseA).toHaveBeenCalledTimes(1);
  expect(pauseB).not.toHaveBeenCalled();
  vi.advanceTimersByTime(LINGER * 2);
  expect(seen).toEqual([false, true]);

  floor.release('b');
  vi.advanceTimersByTime(LINGER);
  expect(seen).toEqual([false, true, false]);
});

test('a hand-over inside the linger never frees the floor', () => {
  const floor = createSoundFloor();
  const seen = [];
  floor.held.subscribe((held) => seen.push(held));
  floor.take('stream');
  floor.release('stream');
  vi.advanceTimersByTime(LINGER - 1);
  floor.take('player');
  vi.advanceTimersByTime(LINGER * 2);
  expect(seen).toEqual([false, true]);
});

test('clear pauses everything and frees the floor at once', () => {
  const floor = createSoundFloor();
  const pause = vi.fn();
  floor.take('a', pause);
  floor.clear();
  expect(pause).toHaveBeenCalledTimes(1);
  expect(get(floor.held)).toBe(false);
});

test('an element holds the floor while it plays, and lets go when paused, ended or removed', () => {
  const floor = createSoundFloor({ linger: 0 });
  const element = Object.assign(new EventTarget(), { pause: vi.fn() });
  const action = takesFloor(element, floor);
  const fire = (name) => {
    element.dispatchEvent(new Event(name));
    vi.advanceTimersByTime(0);
    return get(floor.held);
  };
  expect(fire('play')).toBe(true);
  expect(fire('pause')).toBe(false);
  expect(fire('play')).toBe(true);
  expect(fire('ended')).toBe(false);
  fire('play');
  floor.take('other');
  expect(element.pause).toHaveBeenCalledTimes(1);
  floor.release('other');
  fire('play');
  action.destroy();
  vi.advanceTimersByTime(0);
  expect(get(floor.held)).toBe(false);
});
