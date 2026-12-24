// Chrome on a Mac takes most of a second to open a microphone, whichever one it is and whatever
// is asked of it (eVNGPe). The page cannot shorten that, only begin sooner: at mouse-down
// rather than on release. Recording itself starts at the click.
//
// An early microphone nobody clicks for closes when the pointer leaves, the tab is hidden or
// the button is disabled.
import { stopStream } from './mic-recorder';

// A backstop for a mouse button held down. Browsers may run timers late.
const UNUSED_MS = 3000;

const openMic = () => navigator.mediaDevices.getUserMedia({ audio: true });
const isLive = (stream) => {
  const tracks = stream?.getTracks() ?? [];
  return tracks.length > 0 && tracks.every((track) => track.readyState === 'live');
};

// Asking for permission is left to the click itself.
async function alreadyAllowed() {
  return (await navigator.permissions.query({ name: 'microphone' })).state === 'granted';
}

export function micHeadStart({ isIdle }) {
  // The one early microphone: { stream: Promise<MediaStream|null>, closing, dropped }.
  let early = null;
  let ended = false;

  function drop() {
    if (!early) return;
    clearTimeout(early.closing);
    early.dropped = true;
    early.stream.then(stopStream);
    early = null;
  }

  function begin() {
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
