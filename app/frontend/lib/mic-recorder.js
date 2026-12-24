// Small pieces of the mic button's recorder lifecycle, kept out of the component.

export function stopStream(stream) {
  stream?.getTracks().forEach((track) => track.stop());
}

// What a chat voice note asks of the microphone (eVNGPe). Browsers cancel echo
// by default, which is for calls; a desktop browser has to set that up before
// it can hear the first word, and a note has no reply to cancel. Phones open
// quickly as they are, and their echo canceller also sets the recording level,
// so they keep the default.
export function voiceNoteAudio(win = globalThis) {
  if (win.matchMedia?.('(pointer: coarse)')?.matches) return true;
  return { echoCancellation: false, noiseSuppression: true, autoGainControl: true };
}

// Speech in Opus needs about this much; browsers default to four times it, and
// every byte is waited for after Stop.
export const VOICE_NOTE_BITS_PER_SECOND = 32_000;

export function recorderOptions(Recorder = globalThis.MediaRecorder) {
  const mimeType = ['audio/webm;codecs=opus', 'audio/webm', 'audio/mp4'].find((type) => Recorder.isTypeSupported(type));
  return mimeType ? { mimeType } : {};
}

// A recorder for one chat voice note on an open stream. When it stops, the
// microphone closes and `onstop` gets the audio (null if there was none).
export function voiceNoteRecorder(stream, onstop) {
  const recorder = new MediaRecorder(stream, {
    ...recorderOptions(),
    audioBitsPerSecond: VOICE_NOTE_BITS_PER_SECOND,
  });
  const chunks = [];
  recorder.ondataavailable = (event) => {
    if (event.data.size > 0) chunks.push(event.data);
  };
  recorder.onstop = () => {
    stopStream(stream);
    onstop(chunks.length ? new Blob(chunks, { type: recorder.mimeType || 'audio/webm' }) : null);
  };
  return recorder;
}

// Stops a recorder the button has lost track of, without transcribing it, and closes its mic.
export function abandonRecorder(recorder) {
  if (!recorder) return;
  recorder.onstop = () => stopStream(recorder.stream);
  if (recorder.state !== 'inactive') recorder.stop();
  else stopStream(recorder.stream);
}

export function micErrorMessage(err) {
  if (err?.name === 'NotAllowedError') {
    return 'Microphone access denied. Please allow microphone access in your browser settings.';
  }
  if (err?.name === 'NotFoundError') return 'No microphone found. Please connect a microphone and try again.';
  return 'Could not start recording';
}

// A take from the recorder, ready for the Field's recording upload. The server
// accepts a bare audio/<subtype> type, so codec parameters are dropped
// ("audio/webm;codecs=opus" becomes "audio/webm") and the name gets the
// matching extension.
export function voiceNoteFile(chunks, mimeType, title) {
  const type = (mimeType || 'audio/webm').split(';')[0].trim().toLowerCase();
  const extension = type === 'audio/mp4' ? 'm4a' : type === 'audio/ogg' ? 'ogg' : 'webm';
  const name = `${(title || 'Voice note').replace(/[\\/:*?"<>|]+/g, '-').slice(0, 200)}.${extension}`;
  return new File(chunks, name, { type });
}

// "Voice note · 26 Nov, 09:47", in the person's own clock.
export function voiceNoteTitle(at = new Date(), locale = undefined) {
  const day = at.toLocaleDateString(locale || 'en-GB', { day: 'numeric', month: 'short' });
  const time = at.toLocaleTimeString(locale || 'en-GB', { hour: '2-digit', minute: '2-digit', hour12: false });
  return `Voice note · ${day}, ${time}`;
}

export function formatElapsed(ms) {
  const total = Math.max(0, Math.floor(ms / 1000));
  const minutes = Math.floor(total / 60);
  const seconds = String(total % 60).padStart(2, '0');
  return `${minutes}:${seconds}`;
}
