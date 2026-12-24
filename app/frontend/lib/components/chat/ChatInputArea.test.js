import { fireEvent, render, screen } from '@testing-library/svelte';
import ChatInputArea from './ChatInputArea.svelte';

// The chat page passes agentIsResponding whenever any resident is running.
// It used to disable the whole trigger bar, which made the queued-wake
// button (#252) unreachable from the real page while the standalone bar
// tests passed. A busy resident stays askable from the page itself.
test('a resident already responding can still be asked from the chat page', () => {
  render(ChatInputArea, {
    chat: { id: 'chat', manual_responses: true, respondable: true },
    agents: [
      { id: 'busy', name: 'Busy' },
      { id: 'idle', name: 'Idle' },
    ],
    accountId: 'account',
    agentIsResponding: true,
    activeRuntimeAgentIds: ['busy'],
  });
  expect(screen.getByRole('button', { name: 'Busy' })).toBeEnabled();
  expect(screen.getByRole('button', { name: 'Idle' })).toBeEnabled();
  expect(screen.getByRole('button', { name: 'Ask All' })).toBeEnabled();
});

test('an unrespondable conversation still disables the bar', () => {
  render(ChatInputArea, {
    chat: { id: 'chat', manual_responses: true, respondable: false },
    agents: [{ id: 'one', name: 'One' }],
    accountId: 'account',
  });
  expect(screen.getByRole('button', { name: 'One' })).toBeDisabled();
});

// Voice mode (VoiceMode): an empty composer offers the wave button in place of
// Send when the account's mode is on; when it cannot start, a tap says why.
const chat = { id: 'chat', manual_responses: false, respondable: true };

test('without voice mode the empty composer shows Send', () => {
  render(ChatInputArea, {
    chat,
    accountId: 'account',
    voiceMode: { offered: false, available: false, reason: 'account_disabled' },
  });
  expect(screen.getByRole('button', { name: 'Send message' })).toBeDisabled();
  expect(screen.queryByTestId('voice-mode-button')).toBeNull();
});

test('with voice mode available the empty composer offers the wave button', () => {
  render(ChatInputArea, { chat, accountId: 'account', voiceMode: { offered: true, available: true, reason: null } });
  const wave = screen.getByRole('button', { name: 'Start voice mode' });
  expect(wave).toHaveAttribute('aria-disabled', 'false');
  expect(screen.queryByRole('button', { name: 'Send message' })).toBeNull();
});

test('offered without a key, the wave button explains itself when tapped instead of starting', async () => {
  render(ChatInputArea, {
    chat,
    accountId: 'account',
    voiceMode: { offered: true, available: false, reason: 'no_transcription_key' },
  });
  const wave = screen.getByRole('button', { name: 'Start voice mode' });
  expect(wave).toHaveAttribute('aria-disabled', 'true');
  await fireEvent.click(wave);
  expect(screen.getByTestId('voice-mode-notice')).toHaveTextContent('OpenAI API key');
  expect(screen.queryByTestId('voice-mode-panel')).toBeNull();
});

// Arriving from New Chat's wave (voice-mode-start): voice mode opens once, on
// the conversation page that loads next, and never on a plain visit.
import { armVoiceStart, takeVoiceStart } from '$lib/voice-mode-start';

test('a conversation reached from the New Chat wave opens voice mode', () => {
  armVoiceStart();
  render(ChatInputArea, { chat, accountId: 'account', voiceMode: { offered: true, available: true, reason: null } });
  expect(screen.getByTestId('voice-mode-panel')).toBeInTheDocument();
  expect(takeVoiceStart()).toBe(false);
});

test('a plain visit does not open voice mode', () => {
  render(ChatInputArea, { chat, accountId: 'account', voiceMode: { offered: true, available: true, reason: null } });
  expect(screen.queryByTestId('voice-mode-panel')).toBeNull();
});

test('the wave intent is spent even when the mode cannot start here', () => {
  armVoiceStart();
  render(ChatInputArea, {
    chat,
    accountId: 'account',
    voiceMode: { offered: true, available: false, reason: 'no_transcription_key' },
  });
  expect(screen.queryByTestId('voice-mode-panel')).toBeNull();
  expect(takeVoiceStart()).toBe(false);
});

// Up arrow in the empty composer edits your last message (desktop pointer only).
describe('up arrow edits the last message', () => {
  const desktop = (matches) => window.matchMedia.mockImplementation((query) => ({ matches, media: query }));
  afterEach(() => desktop(false));

  test('an empty box hands the textarea to the page and keeps the key', async () => {
    desktop(true);
    const onEditLast = vi.fn(() => true);
    render(ChatInputArea, { chat, accountId: 'account', onEditLast });
    const box = screen.getByRole('textbox');
    const allowed = await fireEvent.keyDown(box, { key: 'ArrowUp' });
    expect(onEditLast).toHaveBeenCalledWith(box);
    expect(allowed).toBe(false);
  });

  test('with nothing to edit the key is left alone', async () => {
    desktop(true);
    const onEditLast = vi.fn(() => false);
    render(ChatInputArea, { chat, accountId: 'account', onEditLast });
    expect(await fireEvent.keyDown(screen.getByRole('textbox'), { key: 'ArrowUp' })).toBe(true);
  });

  test('a draft in the box keeps the arrow for the cursor', async () => {
    desktop(true);
    const onEditLast = vi.fn(() => true);
    render(ChatInputArea, { chat, accountId: 'account', onEditLast });
    const box = screen.getByRole('textbox');
    await fireEvent.input(box, { target: { value: 'line one\nline two' } });
    expect(await fireEvent.keyDown(box, { key: 'ArrowUp' })).toBe(true);
    expect(onEditLast).not.toHaveBeenCalled();
  });

  test('a draft of only blank lines still keeps the arrow for the cursor', async () => {
    desktop(true);
    const onEditLast = vi.fn(() => true);
    render(ChatInputArea, { chat, accountId: 'account', onEditLast });
    const box = screen.getByRole('textbox');
    await fireEvent.input(box, { target: { value: '\n\n' } });
    expect(await fireEvent.keyDown(box, { key: 'ArrowUp' })).toBe(true);
    expect(onEditLast).not.toHaveBeenCalled();
  });

  test('on a touch screen nothing happens', async () => {
    desktop(false);
    const onEditLast = vi.fn(() => true);
    render(ChatInputArea, { chat, accountId: 'account', onEditLast });
    await fireEvent.keyDown(screen.getByRole('textbox'), { key: 'ArrowUp' });
    expect(onEditLast).not.toHaveBeenCalled();
  });
});

// Daniel, 15 Nov (eqRwnj): a stray tap on the wave while a voice note was recording opened
// voice mode, which took the microphone and lost minutes of speech untranscribed. While the
// mic is recording, stopping it (and so sending) is the only control left.
test('while a voice note is recording, the wave button is gone', async () => {
  const { tick } = await import('svelte');
  let release;
  globalThis.MediaRecorder = class {
    constructor() {
      this.state = 'inactive';
      this.mimeType = 'audio/webm';
    }
    static isTypeSupported() {
      return true;
    }
    start() {
      this.state = 'recording';
    }
    stop() {
      this.state = 'inactive';
    }
  };
  Object.defineProperty(globalThis.navigator, 'mediaDevices', {
    configurable: true,
    value: {
      getUserMedia: () => new Promise((resolve) => (release = () => resolve({ getTracks: () => [{ stop() {} }] }))),
    },
  });

  render(ChatInputArea, { chat, accountId: 'account', voiceMode: { offered: true, available: true, reason: null } });
  expect(screen.getByRole('button', { name: 'Start voice mode' })).toBeInTheDocument();

  await fireEvent.click(screen.getByTitle('Record voice message'));
  release();
  await tick();
  await tick();

  expect(screen.getByTitle('Stop recording')).toBeInTheDocument();
  expect(screen.queryByRole('button', { name: 'Start voice mode' })).toBeNull();
  expect(screen.queryByTestId('voice-mode-button')).toBeNull();
});

// Daniel, 24 Dec (eVNGPe): pressing stop should feel finished. The note goes to the page at the
// press, no spinner stands in for the button, and the note leaves when its message is in.
describe('a stopped voice note', () => {
  let transcription;
  let recorder;
  const settle = () => new Promise((resolve) => setTimeout(resolve, 0));

  beforeEach(() => {
    globalThis.MediaRecorder = class {
      constructor(_stream, options) {
        this.options = options;
        this.state = 'inactive';
        this.mimeType = 'audio/webm';
        recorder = this;
      }
      static isTypeSupported() {
        return true;
      }
      start() {
        this.state = 'recording';
      }
      stop() {
        this.state = 'inactive';
        this.ondataavailable({ data: new Blob(['x'.repeat(this.bytes ?? 2000)]) });
        this.onstop();
      }
    };
    Object.defineProperty(globalThis.navigator, 'mediaDevices', {
      configurable: true,
      value: { getUserMedia: async () => ({ getTracks: () => [{ stop() {} }] }) },
    });
    const answer = (status, body) => new Response(JSON.stringify(body), { status });
    vi.stubGlobal(
      'fetch',
      vi.fn((url) => {
        if (String(url).endsWith('/transcription')) {
          return new Promise((resolve) => (transcription = (status, body) => resolve(answer(status, body))));
        }
        if (String(url).endsWith('/draft'))
          return Promise.resolve(answer(200, { draft: { content: '', revision: 0 } }));
        return Promise.resolve(answer(201, { id: 'm1', draft: { content: '', revision: 2 } }));
      })
    );
  });
  afterEach(() => vi.unstubAllGlobals());

  async function recordAndStop({ bytes, typed } = {}) {
    const onVoiceNote = vi.fn();
    const onSent = vi.fn();
    const { container } = render(ChatInputArea, { chat, accountId: 'account', onVoiceNote, onSent });
    await settle();
    if (typed) await fireEvent.input(screen.getByRole('textbox'), { target: { value: typed } });
    await fireEvent.click(screen.getByTitle('Record voice message'));
    await settle();
    recorder.bytes = bytes;
    await fireEvent.click(screen.getByTitle('Stop recording'));
    return { container, onVoiceNote, onSent };
  }

  test('is handed to the page at the press, and taken back once its message is in', async () => {
    const { container, onVoiceNote, onSent } = await recordAndStop();
    expect(onVoiceNote.mock.calls).toEqual([[{ durationMs: expect.any(Number) }]]);
    expect(container.querySelector('.animate-spin')).toBeNull();

    onSent.mockImplementation(() => expect(onVoiceNote).toHaveBeenCalledTimes(1));
    transcription(200, { text: 'Hello there', audio_signed_id: 'signed' });
    await vi.waitFor(() => expect(onSent).toHaveBeenCalled());
    await vi.waitFor(() => expect(onVoiceNote).toHaveBeenLastCalledWith(null));
    expect(onVoiceNote).toHaveBeenCalledTimes(2);
  });

  test('is taken back when the transcription fails, leaving the recovery card', async () => {
    const { onVoiceNote } = await recordAndStop();
    transcription(422, { error: 'No speech detected', saved: true, audio_signed_id: 's' });
    await vi.waitFor(() => expect(onVoiceNote).toHaveBeenLastCalledWith(null));
    expect(screen.getByText(/No speech detected/)).toBeInTheDocument();
  });

  // Mira, #1461: Enter on a typed draft sent it from under the note and could drop the note's
  // audio; and an unfinished draft must not be published because a note was dictated after it.
  test('over a typed draft, Enter sends nothing and the two wait together for Send', async () => {
    const { onVoiceNote, onSent } = await recordAndStop({ typed: 'Typed first' });
    const box = screen.getByRole('textbox');
    const sends = () => fetch.mock.calls.filter(([url]) => String(url).endsWith('/messages'));
    await fireEvent.keyDown(box, { key: 'Enter' });
    await settle();
    expect(sends()).toHaveLength(0);
    expect(onVoiceNote).toHaveBeenCalledTimes(1);

    transcription(200, { text: 'Then said', audio_signed_id: 'signed' });
    await vi.waitFor(() => expect(box).toHaveValue('Typed first\n\nThen said'));
    expect(onVoiceNote).toHaveBeenLastCalledWith(null);
    expect(sends()).toHaveLength(0);
    // A second note would take the first one's audio with it.
    expect(screen.getByTitle('Record voice message')).toBeDisabled();

    await fireEvent.click(screen.getByRole('button', { name: 'Send message' }));
    await vi.waitFor(() => expect(onSent).toHaveBeenCalled());
    const body = sends()[0][1].body;
    expect(body.get('message[content]')).toBe('Typed first\n\nThen said');
    expect(body.get('audio_signed_id')).toBe('signed');
  });

  test.each([
    ['here', (box) => fireEvent.input(box, { target: { value: '' } })],
    [
      'on another device',
      async () => {
        const saved = () => fetch.mock.calls.some(([, options]) => options?.method === 'PATCH');
        await vi.waitFor(() => expect(saved()).toBe(true), { timeout: 3000 });
        await settle();
        window.dispatchEvent(new Event('focus')); // the server's draft is empty by now
      },
    ],
  ])('waiting for Send is let go when its words are cleared %s', async (_where, clear) => {
    await recordAndStop({ typed: 'Typed first' });
    transcription(200, { text: 'Then said', audio_signed_id: 'signed' });
    const box = screen.getByRole('textbox');
    await vi.waitFor(() => expect(box).toHaveValue('Typed first\n\nThen said'));
    expect(screen.getByTitle('Record voice message')).toBeDisabled();
    await clear(box);
    await vi.waitFor(() => expect(box).toHaveValue(''));
    expect(screen.getByTitle('Record voice message')).toBeEnabled();
  });

  test('is taken back when it was too short to send', async () => {
    const { onVoiceNote } = await recordAndStop({ bytes: 10 });
    await settle();
    expect(onVoiceNote).toHaveBeenLastCalledWith(null);
  });
});
