import { createPlayer } from '$lib/voice-mode-playback';
import { createReplyPicker } from '$lib/voice-mode-replies';
import { accountSpeechEngine, createSpeechSource } from '$lib/speech-source';
import { loadPhonon } from '$lib/phonon-engine';

// The reply side of voice mode (VoiceModePanel): which replies are read
// (the picker) and the one audio element that reads them (the player), tied
// to the speech detector's three moments (#748, #758).
// - speech starts: nothing new is read, and the reply playing and the ones
//   queued behind it are cut off and kept;
// - the burst ends, sent as a turn or discarded as not speech: the cut-off
//   sequence comes back in order, then whatever landed meanwhile. Speaking over
//   a reply never loses it (Daniel, #758: "I do want to hear whatever you have
//   got to say, even if I interrupt it"). The reply that was playing restarts if
//   it had played under RESTART_UNDER seconds, and otherwise plays on from where
//   it paused (the player keeps that audio);
// - End (close) is the only thing that drops it.
export const RESTART_UNDER = 5;

// Read aloud keeps few made replies: they are whole messages, minutes long,
// and only one the browser refused is ever asked for twice.
const READ_ALOUD_KEEP = 3;

// The audio for each reply comes from the speech source (SpeechEngine): made
// here by Phonon, or ElevenLabs' stream, as the server says for that resident.
// A reply that can't be read is reported through onerror and skipped.
export function createReplyReader({
  messages = [],
  onchange,
  onerror,
  mode = 'voice_mode',
  source = createSpeechSource(mode === 'read_aloud' ? { mode, keep: READ_ALOUD_KEEP } : { mode }),
  audio,
}) {
  const picker = createReplyPicker(messages);
  const player = createPlayer({
    ...(audio ? { audio } : {}),
    urlFor: (id, { signal, onAudio } = {}) =>
      source.resolve(id, { signal, ...(onAudio ? { onAudio } : {}) }).then((answer) => answer.url),
    onchange,
    onerror,
  });
  let interrupted = [];
  const read = (ids) => ids.forEach((id) => player.enqueue(id));
  const resume = (current) => {
    const back = interrupted;
    interrupted = [];
    picker.release();
    back.forEach(({ id, at, playing }) => player.enqueue(id, { resume: playing && at >= RESTART_UNDER }));
    read(picker.take(current));
  };

  return {
    take(current) {
      read(picker.take(current));
    },
    // Asks for one reply again (read aloud's "tap to play", after the browser
    // refused to start it without a tap).
    replay(id) {
      player.enqueue(id);
    },
    // Returns what it cut off ({ id, at, playing }, the playing reply first),
    // for the panel's trace.
    speechStarted() {
      picker.hold();
      const cut = player.interrupt();
      interrupted = [...interrupted, ...cut];
      return cut;
    },
    discarded(current) {
      resume(current);
    },
    // What is leaving the speaker now ({ playing, level }), for barge-in.
    heard: () => player.heard(),
    committed(current) {
      resume(current);
    },
    // Terminal: once End begins nothing is read during its drain.
    close() {
      interrupted = [];
      player.close();
      source.close();
    },
  };
}

// The panel's reader, bound to the account's engine (SpeechEngine), which it
// follows from the store the chat page keeps. When the engine changes while
// the panel is open, what the old one was reading stops (closing drops its
// queue and audio) and only what arrives from then on is read, with the new
// one. Under Phonon the model starts loading at once, so the first reply isn't
// also its start-up; a failure shows in PhononStatus. A reply that can't be
// read says why through onnote, and turn-taking goes on.
export function createEngineReader(
  messages,
  { onchange, onnote },
  { create = createReplyReader, preload = loadPhonon, engine = accountSpeechEngine, mode = 'voice_mode' } = {}
) {
  let current = null;
  let reader = null;
  const options = () => ({
    mode,
    messages: messages(),
    onchange,
    onerror: (id, error) => onnote?.(error?.message || 'This reply could not be read aloud.', { id, error }),
  });
  const unsubscribe = engine.subscribe((next) => {
    if (!next || next === current) return;
    current = next;
    reader?.close();
    reader = create(options());
    if (next === 'phonon') preload().catch(() => {});
  });
  return {
    take: (list) => reader.take(list),
    replay: (id) => reader.replay(id),
    speechStarted: () => reader.speechStarted(),
    heard: () => reader?.heard?.() ?? { playing: false, level: null },
    discarded: (list) => reader.discarded(list),
    committed: (list) => reader.committed(list),
    close() {
      unsubscribe();
      reader.close();
    },
  };
}
