// Chrome on a Mac takes most of a second to open a microphone, whichever one it is and whatever
// is asked of it. The page cannot shorten that, only begin sooner: when a mouse settles on the
// mic button, the microphone starts opening, and the click takes what is already on its way.
//
// Nothing is recorded before the click, but the browser's microphone indicator does come on. So
// this happens only where a voice note has been recorded before and the microphone is already
// allowed, and the microphone closes again shortly if no click comes.
import { stopStream } from './mic-recorder';

const USED_KEY = 'mic-button-used';
const SETTLE_MS = 80;
const UNUSED_MS = 3000;

const openMic = () => navigator.mediaDevices.getUserMedia({ audio: true });

export function rememberMicUsed() {
  try {
    localStorage.setItem(USED_KEY, '1');
  } catch {
    // Storage is off: this browser just never gets the head start.
  }
}

async function mayOpenEarly() {
  try {
    if (localStorage.getItem(USED_KEY) !== '1') return false;
    return (await navigator.permissions.query({ name: 'microphone' })).state === 'granted';
  } catch {
    return false;
  }
}

export function micHeadStart() {
  let settling = null;
  // The one early microphone: { stream: Promise<MediaStream|null>, closing, dropped }.
  let early = null;

  function drop() {
    clearTimeout(settling);
    settling = null;
    if (!early) return;
    clearTimeout(early.closing);
    early.dropped = true;
    early.stream.then(stopStream);
    early = null;
  }

  function begin() {
    settling = null;
    if (early) return;
    const mine = { closing: null, dropped: false };
    early = mine;
    mine.stream = mayOpenEarly()
      .then((allowed) => (allowed && !mine.dropped ? openMic() : null))
      .catch(() => null);
    mine.stream.then((stream) => {
      if (early !== mine) return;
      if (stream) mine.closing = setTimeout(drop, UNUSED_MS);
      else early = null;
    });
  }

  return {
    // The pointer is on the button. A touch is already the press, so only a mouse counts.
    settle(event) {
      if (event.pointerType !== 'mouse' || settling || early) return;
      settling = setTimeout(begin, SETTLE_MS);
    },
    // The pointer left. A microphone already opening is left to its own timer.
    leave() {
      clearTimeout(settling);
      settling = null;
    },
    // The press: the early microphone if there is a live one, otherwise a new one.
    async take() {
      clearTimeout(settling);
      settling = null;
      const mine = early;
      early = null;
      if (mine) {
        clearTimeout(mine.closing);
        const stream = await mine.stream;
        if (stream?.getTracks().every((track) => track.readyState === 'live')) return stream;
        stopStream(stream);
      }
      return openMic();
    },
    drop,
  };
}
