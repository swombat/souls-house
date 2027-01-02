import { writable } from 'svelte/store';

// One thing sounds at a time on a conversation page (JVNmwJ). Whatever a
// person starts by hand (Listen, a voice note, a song, an attachment) takes
// the floor: what had it is paused, and Read replies aloud
// (lib/read-aloud.js) holds its queue until the floor is free again, then
// plays on from where it stopped.
//
// Daniel, 2 Jan: he tapped Listen on a long reply while the header's speaker
// was reading the next one, and heard three residents at once.
//
// `held` turns false only after LINGER ms with nobody on the floor: Listen
// hands a finished message from one player to another, and a queue that came
// back in that gap would speak over it.
export const LINGER = 400;

export function createSoundFloor({ linger = LINGER } = {}) {
  const held = writable(false);
  const holders = new Map(); // token -> how to pause it
  let timer = null;

  function settle(now = false) {
    clearTimeout(timer);
    if (holders.size) return held.set(true);
    if (now) return held.set(false);
    timer = setTimeout(() => held.set(false), linger);
  }

  function pauseOthers(token) {
    for (const [other, pause] of [...holders]) {
      if (other === token) continue;
      holders.delete(other);
      pause?.();
    }
  }

  return {
    held: { subscribe: held.subscribe },
    take(token, pause) {
      holders.set(token, pause);
      pauseOthers(token);
      settle();
    },
    // Nothing to do for a token that lost the floor: what took it keeps it.
    release(token) {
      if (holders.delete(token)) settle();
    },
    // The person asked for the queue itself: pause everything, at once.
    clear() {
      pauseOthers(null);
      settle(true);
    },
  };
}

export const soundFloor = createSoundFloor();

// Svelte action for an <audio> or <video> a person plays by hand.
export function takesFloor(element, floor = soundFloor) {
  const take = () => floor.take(element, () => element.pause());
  const release = () => floor.release(element);
  const letGo = ['pause', 'ended', 'emptied', 'error'];
  element.addEventListener('play', take);
  letGo.forEach((name) => element.addEventListener(name, release));
  return {
    destroy() {
      element.removeEventListener('play', take);
      letGo.forEach((name) => element.removeEventListener(name, release));
      release();
    },
  };
}
