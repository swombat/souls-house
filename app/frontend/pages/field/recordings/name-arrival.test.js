import { render, fireEvent, screen, waitFor } from '@testing-library/svelte';
import { vi } from 'vitest';
vi.mock('$lib/cable', () => ({ subscribeToModel: vi.fn(() => vi.fn()), reloadProps: vi.fn() }));
import Recording from './show.svelte';

// Arriving from the Field list's "to name" badge (Pepe, eLmbMj).
const speaker = (id, position, extra = {}) => ({
  id,
  speaker_key: `speaker_${position}`,
  label: `Speaker ${position + 1}`,
  position,
  named: false,
  talk_ms: 0,
  ...extra,
});
const props = {
  account: { id: 'home' },
  recording: { id: 'rec', title: 'Journal', status: 'ready', transcript_revision: 1 },
  transcript: { revision: 1, words: [] },
  speakers: [speaker('one', 0)],
  voices: [{ id: 'alice', name: 'Alice' }],
};

beforeEach(() => {
  Element.prototype.scrollIntoView = vi.fn();
});
afterEach(() => window.history.replaceState(null, '', '/'));

const arrive = (search) => window.history.replaceState(null, '', `/accounts/home/field/recordings/rec${search}`);

test('one unnamed speaker: the picker opens by itself, and the request leaves the URL', async () => {
  arrive('?name=1#speakers');
  render(Recording, props);
  expect(await screen.findByPlaceholderText('Their name')).toBeInTheDocument();
  expect(Element.prototype.scrollIntoView).toHaveBeenCalled();
  expect(window.location.search).toBe('');
  expect(window.location.hash).toBe('#speakers');
});

test('closed to listen first, the picker stays shut when the recording refreshes', async () => {
  arrive('?name=1');
  const component = render(Recording, props);
  const field = await screen.findByPlaceholderText('Their name');
  await fireEvent.keyDown(field, { key: 'Escape' });
  await waitFor(() => expect(screen.queryByPlaceholderText('Their name')).not.toBeInTheDocument());
  await component.rerender({ ...props, speakers: [speaker('one', 0, { talk_ms: 1200 })] });
  await component.rerender({ ...props, recording: { ...props.recording }, voices: [{ id: 'bob', name: 'Bob' }] });
  await new Promise((resolve) => setTimeout(resolve, 50));
  expect(screen.queryByPlaceholderText('Their name')).not.toBeInTheDocument();
});

test('without the request, nothing opens', async () => {
  arrive('');
  render(Recording, props);
  await new Promise((resolve) => setTimeout(resolve, 50));
  expect(screen.queryByPlaceholderText('Their name')).not.toBeInTheDocument();
  expect(Element.prototype.scrollIntoView).not.toHaveBeenCalled();
});

test('several speakers: no picker, the first unnamed "Who\'s this?" takes focus', async () => {
  arrive('?name=1');
  render(Recording, {
    ...props,
    speakers: [speaker('named', 0, { named: true, name: 'Pepe' }), speaker('two', 1), speaker('three', 2)],
  });
  const chips = screen.getAllByTestId('speaker-chip');
  await waitFor(() => expect(document.activeElement).toBe(chips[1]));
  expect(screen.queryByPlaceholderText('Their name')).not.toBeInTheDocument();
});
