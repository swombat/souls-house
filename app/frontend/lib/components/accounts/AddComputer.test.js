import { fireEvent, render, screen } from '@testing-library/svelte';
import { router } from '@inertiajs/svelte';
import { afterEach, beforeEach, expect, test, vi } from 'vitest';
import AddComputer from './AddComputer.svelte';

const offer = {
  id: 'pairingA',
  account_name: 'Home',
  name: "Paulina's Mac",
  volumes: [
    { volume: 'darwin-volume:main', label: 'Main disk', access: 'write' },
    { volume: 'darwin-volume:usb', label: 'Backup', access: 'read' },
  ],
  residents: [{ id: 'nexus', name: 'Claude' }],
};

beforeEach(() => router.post.mockClear?.());
afterEach(() => vi.unstubAllGlobals());

function respond(status, body) {
  vi.stubGlobal(
    'fetch',
    vi.fn(async () => ({ ok: status < 300, status, json: async () => body }))
  );
}

async function enterCode(code) {
  render(AddComputer, { account: { id: 'acct' }, warnings: { write: 'Write warning words.' } });
  await fireEvent.click(screen.getByTestId('add-computer'));
  await fireEvent.input(await screen.findByTestId('pairing-code'), { target: { value: code } });
  await fireEvent.click(screen.getByRole('button', { name: 'Continue' }));
}

test('a code shows the computer, its disks capped at what it offers, and approves what was chosen', async () => {
  respond(200, offer);
  await enterCode('abcd-efgh');
  expect(fetch).toHaveBeenCalledWith(
    '/accounts/acct/computers/pairings/lookup',
    expect.objectContaining({ method: 'POST' })
  );
  expect(await screen.findByTestId('pairing-approve')).toHaveTextContent("Add Paulina's Mac");
  const [main, backup] = screen.getAllByTestId('pairing-access');
  expect([...main.options].map((o) => o.value)).toEqual(['off', 'read', 'write']);
  expect([...backup.options].map((o) => o.value)).toEqual(['off', 'read']);
  await fireEvent.change(main, { target: { value: 'write' } });
  expect(screen.getByText('Write warning words.')).toBeInTheDocument();
  await fireEvent.click(screen.getByTestId('pairing-approve'));
  expect(router.post).toHaveBeenCalledWith(
    '/accounts/acct/computers/pairings',
    {
      code: 'abcd-efgh',
      pairing_id: 'pairingA',
      resident_ids: ['nexus'],
      accesses: { 'darwin-volume:main': 'write', 'darwin-volume:usb': 'read' },
    },
    expect.any(Object)
  );
});

test('a reply that arrives after the dialog was closed is dropped', async () => {
  let release;
  vi.stubGlobal(
    'fetch',
    vi.fn(() => new Promise((resolve) => (release = () => resolve({ ok: true, status: 200, json: async () => offer }))))
  );
  await enterCode('abcd-efgh');
  await fireEvent.keyDown(document.activeElement ?? document.body, { key: 'Escape' });
  release();
  await new Promise((r) => setTimeout(r, 0));
  await fireEvent.click(screen.getByTestId('add-computer'));
  expect(await screen.findByTestId('pairing-code')).toHaveValue('');
  expect(screen.queryByTestId('pairing-approve')).toBeNull();
});

test('an unknown code says so and sends nothing', async () => {
  respond(404, { error: 'No computer is waiting with that code.' });
  await enterCode('ZZZZ-ZZZZ');
  expect(await screen.findByTestId('pairing-error')).toHaveTextContent('No computer is waiting with that code.');
  expect(router.post).not.toHaveBeenCalled();
});

const pocketOffer = {
  id: 'pairingP',
  account_name: 'Home',
  name: 'The stone',
  kind: 'pocket',
  volumes: [],
  capabilities: ['mic', 'camera'],
  residents: [
    { id: 'nexus', name: 'Claude' },
    { id: 'mira', name: 'Mira' },
  ],
};

test('a pocket asks for one resident, says what it creates, and approves without disks', async () => {
  respond(200, pocketOffer);
  await enterCode('pock-etxx');
  const approve = await screen.findByTestId('pairing-approve');
  expect(approve).toBeDisabled();
  expect(screen.queryByTestId('pairing-access')).toBeNull();
  expect(screen.getByTestId('pairing-capabilities')).toHaveTextContent('microphone and camera');
  await fireEvent.click(screen.getByLabelText('Mira'));
  expect(approve).not.toBeDisabled();
  expect(screen.getByText('This creates a new conversation, «The stone», with Mira.')).toBeInTheDocument();
  expect(screen.getByText('Like every conversation here, everyone in this account can read it.')).toBeInTheDocument();
  expect(
    screen.getByText("You'll own this device. Its microphone and camera start off, and only you can turn them on.")
  ).toBeInTheDocument();
  await fireEvent.click(approve);
  expect(router.post).toHaveBeenCalledWith(
    '/accounts/acct/computers/pairings',
    { code: 'pock-etxx', pairing_id: 'pairingP', resident_ids: ['mira'] },
    expect.any(Object)
  );
});

test('a computer that shares no disks can still be added', async () => {
  respond(200, { ...offer, volumes: [] });
  await enterCode('abcd-efgh');
  expect(await screen.findByTestId('pairing-no-disks')).toHaveTextContent('No disks are shared through file tools.');
  expect(screen.queryAllByTestId('pairing-access')).toEqual([]);
  await fireEvent.click(screen.getByTestId('pairing-approve'));
  expect(router.post).toHaveBeenLastCalledWith(
    '/accounts/acct/computers/pairings',
    { code: 'abcd-efgh', pairing_id: 'pairingA', resident_ids: ['nexus'], accesses: {} },
    expect.any(Object)
  );
});

test('every disk can be turned off', async () => {
  respond(200, offer);
  await enterCode('abcd-efgh');
  for (const disk of await screen.findAllByTestId('pairing-access'))
    await fireEvent.change(disk, { target: { value: 'off' } });
  await fireEvent.click(screen.getByTestId('pairing-approve'));
  expect(router.post.mock.lastCall[1].accesses).toEqual({ 'darwin-volume:main': 'off', 'darwin-volume:usb': 'off' });
});
