// Recordings in the Field: pure helpers shared by the Field index and the
// transcript page. Kept free of Svelte so they can be unit tested.

export const TURN_GAP_MS = 1500;
export const UNATTRIBUTED = 'Unattributed';

// Words come from the server as {s, e, t, k, spk}: start and end in ms, the
// text, the kind ('w' word, 's' spacing, 'a' audio event) and the speaker
// label. A turn is consecutive words/events with the same speaker and gaps of
// at most 1.5 s; spacing between two words of one turn joins them. Every
// word/event gets `i`, its position among the timed words. With `keys`
// (label → identity, from speakerKeys), two labels for one voice count as one
// speaker, so their consecutive words join into one turn.
export function buildTurns(words = [], keys = null) {
  const turns = [];
  let current = null;
  let spacing = null;
  let index = 0;

  for (const word of words || []) {
    if (!word) continue;
    if (word.k === 's') {
      if (current) spacing = (spacing ?? '') + (word.t ?? '');
      continue;
    }
    const part = { ...word, spk: word.spk || null, i: index++ };
    const end = part.e ?? part.s;
    if (current && sameSpeaker(current.spk, part.spk, keys) && part.s - current.end <= TURN_GAP_MS) {
      current.parts.push({ k: 's', t: spacing || ' ' });
      current.parts.push(part);
      current.end = Math.max(current.end, end);
    } else {
      current = { spk: part.spk, start: part.s, end, parts: [part] };
      turns.push(current);
    }
    spacing = null;
  }

  return turns.map((turn) => ({ ...turn, text: turn.parts.map((part) => part.t).join('') }));
}

// A transcript that came with the audio has turns, not timed words: {spk, s,
// t} with s in ms or null. Each becomes one untimed part, so the page shows it
// without word highlighting and seeks only where a start was given.
export function suppliedTurns(turns = []) {
  return (turns || [])
    .map((turn, index) => ({ turn, index }))
    .filter(({ turn }) => turn && turn.t)
    .map(({ turn, index }) => {
      const start = Number.isFinite(turn.s) ? turn.s : null;
      return {
        spk: turn.spk || null,
        start,
        end: start,
        index,
        parts: [{ k: 'w', t: turn.t, s: start, i: null, whole: true }],
        text: turn.t,
      };
    });
}

// What the server needs to find a line again: its first and last timed word,
// or, for a supplied transcript, the turn's position in the stored list.
export function lineAddress(turn) {
  if (turn.index != null) return { index: turn.index };
  const timed = turn.parts.filter((part) => part.k !== 's');
  return { first: timed[0].i, last: timed[timed.length - 1].i };
}

// The timed words across all turns, in order, for finding the one playing.
export function timedWords(turns) {
  return turns.flatMap((turn) => turn.parts.filter((part) => part.k !== 's'));
}

// The `i` of the word playing at `ms`, or -1. `list` is sorted by start.
export function activeWordIndex(list, ms) {
  if (ms == null || !list?.length) return -1;
  let low = 0;
  let high = list.length - 1;
  let found = -1;
  while (low <= high) {
    const mid = (low + high) >> 1;
    if (list[mid].s <= ms) {
      found = mid;
      low = mid + 1;
    } else {
      high = mid - 1;
    }
  }
  if (found < 0) return -1;
  const word = list[found];
  return ms < (word.e ?? word.s) ? word.i : -1;
}

// A null-prototype map: speaker labels come from supplied transcripts too,
// and a label such as "__proto__" must read as a name, not a property.
export function speakerNames(speakers = []) {
  const names = Object.create(null);
  for (const speaker of speakers || []) names[speaker.label] = speaker.name || speaker.default_name || speaker.label;
  return names;
}

function sameSpeaker(a, b, keys) {
  if (a === b) return true;
  if (!keys || !a || !b) return false;
  return (keys[a] ?? a) === (keys[b] ?? b);
}

// Who a speaker is: the voice a person linked it to, or this diarized speaker
// alone. Scribe sometimes hears one person as two speakers; once both are
// linked to one voice they are one person. Never by name equality.
export function speakerIdentity(speaker) {
  return speaker.voice_id ? `voice:${speaker.voice_id}` : `speaker:${speaker.label}`;
}

export function speakerKeys(speakers = []) {
  const keys = Object.create(null);
  for (const speaker of speakers || []) keys[speaker.label] = speakerIdentity(speaker);
  return keys;
}

// One entry per person, in order of first appearance: `parts` are the
// diarized speakers, `speaker` stands for them all (the part with the longest
// clean clip, carrying the summed talk time, or null when any is unknown).
export function groupSpeakers(speakers = []) {
  const groups = new Map();
  const ordered = [...(speakers || [])].sort((a, b) => (a.position ?? 0) - (b.position ?? 0));
  for (const speaker of ordered) {
    const key = speakerIdentity(speaker);
    if (!groups.has(key)) groups.set(key, []);
    groups.get(key).push(speaker);
  }
  return [...groups].map(([key, parts]) => {
    const clipped = parts.filter((part) => part.clip_start_ms != null && part.clip_end_ms != null);
    const representative = clipped.length
      ? clipped.reduce((best, part) => ((part.talk_ms || 0) > (best.talk_ms || 0) ? part : best))
      : parts[0];
    const talk = parts.every((part) => part.talk_ms != null)
      ? parts.reduce((sum, part) => sum + part.talk_ms, 0)
      : null;
    return { key, parts, speaker: { ...representative, talk_ms: talk } };
  });
}

// The parts of a card the house named by voice (auto_named), whichever part
// stands for the card. A merged card may mix a person's naming with an
// automatic one: the automatic provenance still shows, and "Not them"
// reaches only these parts, never a person's assignment.
export function automaticParts(parts = []) {
  return (parts || []).filter((part) => part.named && part.auto_named);
}

export function turnSpeakerName(turn, names) {
  if (!turn.spk) return UNATTRIBUTED;
  return names[turn.spk] || turn.spk;
}

// 00:00, or 1:02:03 past the hour.
export function formatClock(ms) {
  const total = Math.max(0, Math.floor((ms || 0) / 1000));
  const hours = Math.floor(total / 3600);
  const minutes = Math.floor((total % 3600) / 60);
  const seconds = total % 60;
  const pad = (n) => String(n).padStart(2, '0');
  return hours ? `${hours}:${pad(minutes)}:${pad(seconds)}` : `${pad(minutes)}:${pad(seconds)}`;
}

// "3 h 20 m", "2 h 05 m", "20 h", "45 m", "40 s".
export function formatDuration(ms) {
  if (ms == null) return '';
  const value = Math.max(0, ms);
  if (value > 0 && value < 60000) return `${Math.round(value / 1000)} s`;
  const totalMinutes = Math.floor(value / 60000);
  const hours = Math.floor(totalMinutes / 60);
  const minutes = totalMinutes % 60;
  if (!hours) return `${minutes} m`;
  if (!minutes) return `${hours} h`;
  return `${hours} h ${String(minutes).padStart(2, '0')} m`;
}

export function allowanceLine(allowance) {
  if (!allowance) return '';
  const days = allowance.window_days || 30;
  const used = formatDuration(allowance.used_ms || 0);
  if (allowance.unlimited) {
    let open = `${used} used in the last ${days} days (no limit)`;
    if ((allowance.pending_ms || 0) > 0) open += `, ${formatDuration(allowance.pending_ms)} still transcribing`;
    return open;
  }
  const limit = formatDuration(allowance.limit_ms || 0);
  let line = `${used} of ${limit} used in the last ${days} days`;
  if ((allowance.pending_ms || 0) > 0) line += ` (${formatDuration(allowance.pending_ms)} still transcribing)`;
  return line;
}

export function remainingMs(allowance) {
  if (!allowance || allowance.unlimited) return null;
  return Math.max(0, (allowance.limit_ms || 0) - (allowance.used_ms || 0));
}

// Advisory only: the server's probe decides.
export function preflightProblem(durationMs, allowance) {
  const left = remainingMs(allowance);
  if (durationMs == null || !Number.isFinite(durationMs) || left == null || durationMs <= left) return '';
  return `This recording is ${formatDuration(durationMs)}; ${formatDuration(left)} left in this ${allowance.window_days || 30}-day window.`;
}

// "Venue planning with Priya and Tomás" → 3: two named, plus you. A hint only.
export function guessSpeakers(title) {
  if (!title || !/(\w+) and (\w+)/i.test(title)) return null;
  return { count: 3, reason: '2 named + you' };
}

export function recordingStatusLine(item) {
  switch (item?.status) {
    case 'probing':
      return 'Checking the recording…';
    case 'queued':
    case 'transcribing':
      return 'Transcribing…';
    case 'ready':
      return item.speaker_names?.length ? item.speaker_names.join(', ') : 'Ready';
    case 'rejected':
      return item.failure_reason || "This recording couldn't be used.";
    case 'failed':
      return item.failure_reason || "The transcription didn't work.";
    default:
      return '';
  }
}

export function recordingsTabPath(accountId, recordingId = null) {
  const base = `/accounts/${accountId}/field?tab=recordings`;
  return recordingId ? `${base}&item=${encodeURIComponent(`recording-${recordingId}`)}` : base;
}

// Where the list's "speakers to name" badge goes: the recording, at its
// Speakers, asking to name (Pepe, eLmbMj: "one less click").
export const NAME_SPEAKERS_PARAM = 'name';
export function nameSpeakersPath(showUrl) {
  return showUrl ? `${showUrl}?${NAME_SPEAKERS_PARAM}=1#speakers` : null;
}

// What arriving from that badge does, given the page's speaker groups (one
// per person). With one person in the whole recording, still unnamed, there
// is no question whose voice is left, so the picker opens on them. Otherwise
// the page only focuses the first unnamed "Who's this?": "1 speaker to name"
// out of three doesn't say which one.
export function nameArrival(groups) {
  const waiting = groups.filter((group) => !group.speaker.named && !group.speaker.ignored);
  if (!waiting.length) return { kind: 'none' };
  if (groups.length === 1) return { kind: 'open', key: waiting[0].key };
  return { kind: 'focus', key: waiting[0].key };
}

// The server asks "same Priya?" with errors.name_match as a JSON string.
export function parseNameMatch(value) {
  if (!value) return null;
  if (typeof value === 'object') return value;
  try {
    return JSON.parse(value);
  } catch {
    return null;
  }
}

// The speaker picker gets a filter box once it lists more than this many
// people (Daniel, 2026-10-12: past ten, scrolling for a name is too hard).
export const SPEAKER_FILTER_THRESHOLD = 10;

// Case- and accent-insensitive substring match on a person's name.
export function speakerQueryMatches(name, query) {
  const fold = (value) =>
    String(value || '')
      .normalize('NFD')
      .replace(/[\u0300-\u036f]/g, '')
      .toLowerCase()
      .trim();
  const needle = fold(query);
  return !needle || fold(name).includes(needle);
}
