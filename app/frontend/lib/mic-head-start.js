// Chrome on a Mac takes most of a second to open a microphone, whichever one it is and whatever
// is asked of it (eVNGPe). The page cannot shorten that, only begin sooner:
//
// - at mouse-down rather than on release, for everyone;
// - when the mouse settles on the button, only for someone who chose that in their settings,
//   because it switches a live microphone on before they press anything.
//
// An early microphone nobody presses for closes when the pointer leaves, the tab is hidden or
// the button is disabled. Recording always starts at the press.
import { stopStream } from './mic-recorder';

const SETTLE_MS = 80;
// A backstop for a pointer left resting on the button. Browsers may run timers late.
const UNUSED_MS = 3000;

const openMic = () => navigator.mediaDevices.getUserMedia({ audio: true });
const isLive = (stream) => {
  const tracks = stream?.getTracks() ?? [];
  return tracks.length > 0 && tracks.every((track) => track.readyState === 'live');
};

// The choice belongs to one person in one browser: microphones differ between computers.
const hoverKey = (userId) => `mic-opens-on-hover:${userId}`;

export function micOpensOnHover(userId) {
  try {
    return !!userId && localStorage.getItem(hoverKey(userId)) === '1';
  } catch {
    return false;
  }
}

// Returns whether the choice was kept.
export function setMicOpensOnHover(userId, on) {
  try {
    if (on) localStorage.setItem(hoverKey(userId), '1');
    else localStorage.removeItem(hoverKey(userId));
    return true;
  } catch {
    return false;
  }
}

// Asking for permission is left to the click itself.
async function alreadyAllowed() {
  return (await navigator.permissions.query({ name: 'microphone' })).state === 'granted';
}

export function micHeadStart({ isIdle, opensOnHover }) {
  let settling = null;
  // The one early microphone: { stream: Promise<MediaStream|null>, closing, dropped }.
  let early = null;
  let ended = false;

  function stopSettling() {
    clearTimeout(settling);
    settling = null;
  }

  function drop() {
    stopSettling();
    if (!early) return;
    clearTimeout(early.closing);
    early.dropped = true;
    early.stream.then(stopStream);
    early = null;
  }

  function begin() {
    stopSettling();
    if (early) return;
    const mine = { closing: null, dropped: false };
    early = mine;
    mine.stream = alreadyAllowed()
      .then((allowed) => (allowed && !mine.dropped ? openMic() : null))
      .catch(() => null);
    mine.stream.then((stream) => {
      if (early !== mine) return;
      if (stream) mine.closing = setTimeout(drop, UNUSED_MS);
      else early = null;
    });
  }

  return {
    // Spread onto the button. Recording itself stays on the click, so pressing and dragging
    // away still cancels.
    handlers: {
      onpointerenter(event) {
        if (event.pointerType !== 'mouse' || settling || early || !isIdle() || !opensOnHover()) return;
        settling = setTimeout(begin, SETTLE_MS);
      },
      // A touch may still turn into a scroll, so it waits for the click. Control-click on a Mac
      // opens the context menu while reporting the main button.
      onpointerdown(event) {
        if (event.pointerType === 'mouse' && event.button === 0 && !event.ctrlKey && isIdle()) begin();
      },
      onpointerleave: drop,
      onpointercancel: drop,
      oncontextmenu: drop,
    },
    // The click: the early microphone if there is a live one, otherwise a new one. Null if the
    // button went away meanwhile: a page someone has left must not ask for their microphone.
    async take() {
      stopSettling();
      const mine = early;
      early = null;
      if (mine) {
        clearTimeout(mine.closing);
        const stream = await mine.stream;
        if (isLive(stream)) return stream;
        stopStream(stream);
      }
      return ended ? null : openMic();
    },
    drop,
    end() {
      ended = true;
      drop();
    },
  };
}
