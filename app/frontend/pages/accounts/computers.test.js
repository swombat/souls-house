import { fireEvent, render, screen } from '@testing-library/svelte';
import { router } from '@inertiajs/svelte';
import { beforeEach, expect, test, vi } from 'vitest';
import Computers from './computers.svelte';

const { syncUpdate } = vi.hoisted(() => ({ syncUpdate: vi.fn() }));
vi.mock('$lib/use-sync', () => ({ createDynamicSync: () => syncUpdate }));

const device = {
  id: 'dev1',
  name: "Daniel's Mac",
  paused: false,
  connected: true,
  residents: [
    { id: 'mira', name: 'Mira', execute: true, desktop: false, volumes: [{ volume: 'Data', access: 'read' }] },
  ],
};
const props = {
  account: { id: 'acct', name: 'Home' },
  can_manage: true,
  can_add: true,
  devices: [device],
  warnings: { execute: 'Execute warning words.', desktop: 'Desktop warning words.' },
};

beforeEach(() => router.patch.mockClear());

test('turning desktop on asks first, shows the warning, and a cancel sends nothing', async () => {
  render(Computers, props);
  const desktop = screen.getByLabelText('Use apps (desktop)');
  await fireEvent.click(desktop);
  expect(await screen.findByText('Desktop warning words.')).toBeInTheDocument();
  expect(screen.getByText("Let Mira use apps on Daniel's Mac?")).toBeInTheDocument();
  await fireEvent.click(screen.getByRole('button', { name: 'Cancel' }));
  expect(router.patch).not.toHaveBeenCalled();
  expect(screen.getAllByRole('switch', { hidden: true })[1]).toHaveAttribute('aria-checked', 'false');
});

test('Chrome is a switch of its own that asks first and says what else it needs', async () => {
  const { rerender } = render(Computers, { ...props, warnings: { browser: 'Browser warning words.' } });
  await fireEvent.click(screen.getByLabelText('Use Chrome'));
  expect(await screen.findByText('Browser warning words.')).toBeInTheDocument();
  expect(screen.getByText("Let Mira use Chrome on Daniel's Mac?")).toBeInTheDocument();
  await fireEvent.click(screen.getByRole('button', { name: 'Allow' }));
  expect(router.patch.mock.calls[0][1]).toEqual({
    control: 'authority',
    resident_id: 'mira',
    permission: 'browser',
    value: true,
  });
  const allowed = { ...device, residents: [{ ...device.residents[0], browser: true }] };
  await rerender({ ...props, devices: [allowed] });
  expect(screen.getByRole('link', { name: 'its extension added to Chrome' })).toHaveAttribute(
    'href',
    'https://chromewebstore.google.com/detail/kbefeccjdoigfffocalbjhfeenpgdonf'
  );
});

test('a resident who joined after pairing can be added, and commands say why they stay off', async () => {
  const { rerender } = render(Computers, {
    ...props,
    devices: [{ ...device, addable_residents: [{ id: 'reed', name: 'Reed' }] }],
  });
  await fireEvent.click(screen.getByRole('button', { name: 'Reed' }));
  expect(router.patch.mock.calls[0][1]).toEqual({ control: 'add_resident', resident_id: 'reed' });
  router.patch.mock.calls[0][2].onFinish();

  const reed = { id: 'reed', name: 'Reed', execute: false, desktop: false, volumes: [], unknown_locally: true };
  await rerender({ ...props, devices: [{ ...device, residents: [reed], addable_residents: [] }] });
  expect(screen.queryByText('Add a resident')).not.toBeInTheDocument();
  expect(screen.getByLabelText('Run commands')).toBeDisabled();
  expect(screen.getByLabelText('Use Chrome')).toBeEnabled();
  // Never "pair again", and nothing to turn on there: only an update.
  const note = () => screen.getByTestId('unknown-locally');
  expect(note()).toHaveTextContent('v0.7.5');

  await rerender({ ...props, devices: [{ ...device, connected: false, residents: [reed], addable_residents: [] }] });
  expect(note()).toHaveTextContent('Reconnect it');
});

test('a Windows computer, which has no Chrome bridge yet, offers no Chrome switch', () => {
  const residents = [{ ...device.residents[0], volumes: [{ volume: 'windows-folder:ab12', access: 'read' }] }];
  render(Computers, { ...props, devices: [{ ...device, residents }] });
  expect(screen.queryByLabelText('Use Chrome')).not.toBeInTheDocument();
});

test('allowing sends only the switch that was turned on', async () => {
  render(Computers, props);
  await fireEvent.click(screen.getByLabelText('Use apps (desktop)'));
  await fireEvent.click(await screen.findByRole('button', { name: 'Allow' }));
  expect(router.patch).toHaveBeenCalledWith(
    '/accounts/acct/computers/dev1',
    { control: 'authority', resident_id: 'mira', permission: 'desktop', value: true },
    expect.any(Object)
  );
});

test('turning a power off needs no confirmation', async () => {
  render(Computers, props);
  await fireEvent.click(screen.getByLabelText('Run commands'));
  expect(screen.queryByText('Execute warning words.')).not.toBeInTheDocument();
  expect(router.patch).toHaveBeenCalledWith(
    '/accounts/acct/computers/dev1',
    { control: 'authority', resident_id: 'mira', permission: 'execute', value: false },
    expect.any(Object)
  );
});

test('a member without admin rights sees the computer but cannot change it', () => {
  render(Computers, { ...props, can_manage: false });
  // Adding a computer is open to every member (YMamQY JDbRxw); changing one is not.
  expect(screen.getByTestId('add-computer')).toBeInTheDocument();
  expect(screen.getByText("Daniel's Mac")).toBeInTheDocument();
  expect(screen.getByText('Data')).toBeInTheDocument();
  expect(screen.getByLabelText('Run commands')).toBeDisabled();
  expect(screen.queryByRole('button', { name: /Pause/ })).not.toBeInTheDocument();
});

test('a member can change the computer they added, and only that one', async () => {
  const theirs = { ...device, can_manage: true };
  const other = { ...device, id: 'dev2', name: 'Studio', can_manage: false };
  render(Computers, { ...props, can_manage: false, devices: [theirs, other] });
  expect(
    screen.getByText(
      'You can change the computers you added. Only an owner or admin of this account can change the others.'
    )
  ).toBeInTheDocument();
  await fireEvent.click(screen.getByRole('button', { name: "Show settings for Daniel's Mac" }));
  await fireEvent.click(screen.getByRole('button', { name: 'Show settings for Studio' }));
  const [mine, notMine] = screen.getAllByLabelText('Run commands');
  expect(mine).not.toBeDisabled();
  expect(notMine).toBeDisabled();
  expect(screen.getAllByRole('button', { name: /Pause/ })).toHaveLength(1);
});

const week = (counts) => counts.map((jobs, i) => ({ date: `2026-11-0${i + 1}`, jobs }));

test('a fleet starts as summary cards; the chevron opens one computer’s settings', async () => {
  const second = { ...device, id: 'dev2', name: 'Studio', connected: false, residents: [] };
  render(Computers, { ...props, devices: [device, second] });
  expect(screen.queryByLabelText('Run commands')).not.toBeInTheDocument();
  expect(screen.getByTestId('fleet-summary')).toHaveTextContent('2 computers 1 online now');
  await fireEvent.click(screen.getByRole('button', { name: "Show settings for Daniel's Mac" }));
  expect(screen.getByLabelText('Run commands')).toBeInTheDocument();
  expect(screen.getAllByTestId('computer')[1]).toHaveAttribute('data-status', 'offline');
});

test('the card shows who it serves, the week’s jobs and failures, and disks by kind not by key', () => {
  const busy = {
    ...device,
    activity: { days: week([0, 2, 0, 5, 1, 0, 3]), failed: 2, last_job_at: new Date().toISOString() },
    residents: [{ ...device.residents[0], volumes: [{ volume: 'linux-volume:ed42b0876631aa', access: 'write' }] }],
  };
  render(Computers, { ...props, devices: [busy] });
  expect(screen.getByTestId('computer-access-summary')).toHaveTextContent('Mira');
  expect(screen.getByLabelText('runs commands')).toBeInTheDocument();
  expect(screen.getByText('2 failed')).toBeInTheDocument();
  expect(screen.getByTestId('computer-week-jobs')).toHaveTextContent('11 jobs');
  expect(screen.getByText('just now')).toBeInTheDocument();
  expect(screen.getByText(/Linux disk/)).toBeInTheDocument();
  expect(screen.queryByText('linux-volume:ed42b0876631aa')).not.toBeInTheDocument();
});

const reported = {
  ...device,
  ceiling: {
    reported_at: '2026-11-10T15:00:00Z',
    current: true,
    residents: {
      mira: [
        { volume: 'Data', access: 'write' },
        { volume: 'Photos', access: 'read' },
      ],
    },
  },
};
const withReport = { ...props, devices: [reported], warnings: { ...props.warnings, write: 'Write warning words.' } };

test('without a report from the computer, folders stay read-only and say why', () => {
  render(Computers, props);
  expect(screen.queryByLabelText('Data')).not.toBeInTheDocument();
  expect(screen.getByText(/hasn't said which folders it allows yet/)).toBeInTheDocument();
});

test('with a report, each folder offers no more than the computer allows', () => {
  render(Computers, withReport);
  const photos = screen.getByLabelText('Photos');
  expect(photos).toHaveValue('off');
  expect(photos.querySelector('option[value="read"]')).not.toBeDisabled();
  expect(photos.querySelector('option[value="write"]')).toBeDisabled();
  expect(screen.getByLabelText('Data').querySelector('option[value="write"]')).not.toBeDisabled();
});

test('lowering a folder is sent at once with only that folder', async () => {
  render(Computers, withReport);
  await fireEvent.change(screen.getByLabelText('Data'), { target: { value: 'off' } });
  expect(screen.queryByText('Write warning words.')).not.toBeInTheDocument();
  expect(router.patch).toHaveBeenCalledWith(
    '/accounts/acct/computers/dev1',
    { control: 'volume', resident_id: 'mira', volume: 'Data', access: 'off' },
    expect.any(Object)
  );
});

test('every move into write asks first, and a cancel sends nothing and puts the choice back', async () => {
  render(Computers, withReport);
  await fireEvent.change(screen.getByLabelText('Data'), { target: { value: 'write' } });
  expect(await screen.findByText('Write warning words.')).toBeInTheDocument();
  await fireEvent.click(screen.getByRole('button', { name: 'Cancel' }));
  expect(router.patch).not.toHaveBeenCalled();
  expect(screen.getByLabelText('Data')).toHaveValue('read');

  await fireEvent.change(screen.getByLabelText('Data'), { target: { value: 'write' } });
  await fireEvent.click(await screen.findByRole('button', { name: 'Allow' }));
  expect(router.patch).toHaveBeenCalledWith(
    '/accounts/acct/computers/dev1',
    { control: 'volume', resident_id: 'mira', volume: 'Data', access: 'write' },
    expect.any(Object)
  );
});

test('a grant the computer no longer lists can still be lowered, and says so', () => {
  const lowered = {
    ...reported,
    ceiling: { ...reported.ceiling, current: false, residents: { mira: [] } },
  };
  render(Computers, { ...withReport, devices: [lowered] });
  const data = screen.getByLabelText('Data');
  expect(data).toHaveValue('read');
  expect(data.querySelector('option[value="off"]')).not.toBeDisabled();
  expect(data.querySelector('option[value="write"]')).toBeDisabled();
  expect(screen.getByText(/no longer lists this much access/)).toBeInTheDocument();
  expect(screen.getByText(/on an earlier connection; it may have changed since/)).toBeInTheDocument();
});

test('the short disk id shows on every screen size, and a resident with nothing on is not called folders only', () => {
  const idle = {
    ...device,
    residents: [
      { id: 'mira', name: 'Mira', execute: false, desktop: false, volumes: [] },
      {
        id: 'lume',
        name: 'Lume',
        execute: false,
        desktop: false,
        volumes: [{ volume: 'linux-volume:ed42b0876631aa', access: 'read' }],
      },
    ],
  };
  render(Computers, { ...props, devices: [idle] });
  const id = screen.getByText('ed42b087');
  expect(id.className).not.toMatch(/\bhidden\b/);
  const chips = screen.getByTestId('computer-access-summary').querySelectorAll('li');
  expect(chips[0]).toHaveAttribute('title', 'Mira: nothing allowed yet');
  expect(chips[1]).toHaveAttribute('title', 'Lume: folders');
});

test('the write confirmation names the disk, not its raw key', async () => {
  const mac = {
    ...device,
    residents: [{ ...device.residents[0], volumes: [] }],
    ceiling: {
      reported_at: '2026-11-10T15:00:00Z',
      current: true,
      residents: { mira: [{ volume: 'darwin-volume:9a1fe20c77', access: 'write' }] },
    },
  };
  render(Computers, { ...withReport, devices: [mac] });
  await fireEvent.change(screen.getByLabelText(/Mac disk/), { target: { value: 'write' } });
  expect(await screen.findByText("Let Mira write to Mac disk 9a1fe20c on Daniel's Mac?")).toBeInTheDocument();
});

test('the page listens for its computers connecting or dropping and reloads only the devices', () => {
  render(Computers, props);
  expect(syncUpdate).toHaveBeenLastCalledWith({ 'ComputerStatus:acct': ['devices'] });
});

test('says when the Mac has not allowed commands, only for a resident with Run commands on', () => {
  const macDevice = {
    ...device,
    commands_off_locally: true,
    residents: [{ ...device.residents[0], volumes: [{ volume: 'darwin-volume:main', access: 'read' }] }],
  };
  const { unmount } = render(Computers, { ...props, devices: [macDevice] });
  expect(screen.getByTestId('commands-off-locally')).toHaveTextContent(
    "This Mac hasn't allowed commands yet. Turn on “Let residents run commands on this Mac” in its menu bar."
  );
  unmount();

  const resident = { ...macDevice.residents[0], execute: false };
  const { unmount: unmount2 } = render(Computers, { ...props, devices: [{ ...macDevice, residents: [resident] }] });
  expect(screen.queryByTestId('commands-off-locally')).not.toBeInTheDocument();
  unmount2();

  // Allowed, or not known: nothing new is said.
  for (const value of [false, undefined]) {
    const { unmount: u } = render(Computers, { ...props, devices: [{ ...device, commands_off_locally: value }] });
    expect(screen.queryByTestId('commands-off-locally')).not.toBeInTheDocument();
    u();
  }
});

test('says when the Mac still refuses this resident without telling its owner to turn on a switch that is on', () => {
  const macDevice = {
    ...device,
    commands_off_locally: false,
    residents: [
      {
        ...device.residents[0],
        execute: true,
        commands_off_locally: true,
        volumes: [{ volume: 'darwin-volume:main', access: 'read' }],
      },
    ],
  };
  render(Computers, { ...props, devices: [macDevice] });
  const note = screen.getByTestId('commands-off-locally');
  expect(note).toHaveTextContent('This Mac still refuses commands for Mira');
  expect(note).toHaveTextContent('Allow commands for everyone here…');
  expect(note).not.toHaveTextContent("hasn't allowed commands yet");
});

test('does not say "this Mac" on Linux and shows per-resident commands-off warning on mixed Linux ceilings', () => {
  const linuxAllOff = {
    ...device,
    id: 'dell',
    name: 'omarchidell',
    commands_off_locally: true,
    residents: [
      {
        id: 'mira',
        name: 'Mira',
        execute: true,
        commands_off_locally: true,
        desktop: false,
        volumes: [{ volume: 'linux-volume:root', access: 'read' }],
      },
    ],
  };
  const { unmount } = render(Computers, { ...props, devices: [linuxAllOff] });
  const note = screen.getByTestId('commands-off-locally');
  expect(note.textContent).not.toContain('Mac');
  expect(note.textContent).toContain('souls-house-companion commands on');
  unmount();

  // Mixed Dell ceiling: Lume has execute locally, Mira does not.
  const linuxMixed = {
    ...linuxAllOff,
    commands_off_locally: false,
    residents: [
      {
        id: 'lume',
        name: 'Lume',
        execute: true,
        commands_off_locally: false,
        desktop: false,
        volumes: [{ volume: 'linux-volume:root', access: 'write' }],
      },
      {
        id: 'mira',
        name: 'Mira',
        execute: true,
        commands_off_locally: true,
        desktop: false,
        volumes: [{ volume: 'linux-volume:root', access: 'read' }],
      },
    ],
  };
  const { unmount: unmountMixed } = render(Computers, { ...props, devices: [linuxMixed] });
  const notes = screen.getAllByTestId('commands-off-locally');
  expect(notes).toHaveLength(1);
  expect(notes[0].textContent).not.toContain('Mac');
  expect(notes[0].textContent).toContain('Mira');
  expect(notes[0].textContent).toContain('souls-house-companion policy apply');
  expect(notes[0].textContent).toContain('would allow every resident');
  unmountMixed();

  // Unknown platform stays neutral instead of assuming Mac.
  const unknownOs = { ...device, commands_off_locally: true };
  render(Computers, { ...props, devices: [unknownOs] });
  expect(screen.getByTestId('commands-off-locally').textContent).not.toContain('Mac');
});

test('Add a computer follows can_add, not can_manage', () => {
  render(Computers, { ...props, can_manage: false, can_add: false });
  expect(screen.queryByTestId('add-computer')).not.toBeInTheDocument();
});

const stone = {
  id: 'pk1',
  name: 'The stone',
  kind: 'pocket',
  paused: false,
  connected: true,
  can_manage: true,
  residents: [{ id: 'mira', name: 'Mira', execute: false, desktop: false, volumes: [] }],
  pocket: {
    owner_name: 'Paulina',
    owned_by_you: false,
    capabilities: ['mic', 'camera'],
    mic: true,
    camera: false,
    chat_id: 'chat9',
    chat_title: 'Stone talk',
    chat_private: false,
    conversation_choices: [],
  },
};

test('a pocket shows its owner, its chat and capture switches, and none of the disk controls', async () => {
  render(Computers, { ...props, devices: [stone] });
  expect(screen.getByTestId('pocket-owner')).toHaveTextContent('Owner: Paulina');
  expect(screen.getByTestId('pocket-talks-to')).toHaveTextContent('Talks to Mira in «Stone talk»');
  expect(screen.getByRole('link', { name: '«Stone talk»' })).toHaveAttribute('href', '/accounts/acct/chats/chat9');
  expect(screen.queryByLabelText('Run commands')).not.toBeInTheDocument();
  expect(screen.queryByText('Folders')).not.toBeInTheDocument();
  // Not the owner: an off switch cannot be turned on, an on switch can be turned off.
  expect(screen.getByLabelText('Camera')).toBeDisabled();
  expect(screen.getByText('Only Paulina can turn this on')).toBeInTheDocument();
  await fireEvent.click(screen.getByLabelText('Microphone'));
  expect(router.patch).toHaveBeenCalledWith(
    '/accounts/acct/computers/pk1',
    { control: 'capture', capability: 'mic', value: 'false' },
    expect.any(Object)
  );
});

test('the owner can turn a capture on', async () => {
  const mine = { ...stone, pocket: { ...stone.pocket, owned_by_you: true } };
  render(Computers, { ...props, devices: [mine] });
  await fireEvent.click(screen.getByLabelText('Camera'));
  expect(router.patch).toHaveBeenCalledWith(
    '/accounts/acct/computers/pk1',
    { control: 'capture', capability: 'camera', value: 'true' },
    expect.any(Object)
  );
});

test('the owner can point the stone at a new private conversation; nobody else sees the picker', async () => {
  const mine = { ...stone, pocket: { ...stone.pocket, owned_by_you: true } };
  const { unmount } = render(Computers, { ...props, devices: [stone] });
  expect(screen.queryByTestId('pocket-conversation')).toBeNull();
  unmount();

  render(Computers, { ...props, devices: [mine] });
  const picker = screen.getByTestId('pocket-conversation');
  expect(picker.textContent).toContain('A new conversation');
});

test('the pencil renames a computer without opening its card, and the field closes when the server has answered', async () => {
  const two = [device, { ...device, id: 'dev2', name: 'Dell' }];
  render(Computers, { ...props, devices: two });
  await fireEvent.click(screen.getByRole('button', { name: 'Rename Dell' }));
  const field = screen.getByLabelText('Name of this device');
  expect(field).toHaveValue('Dell');
  await fireEvent.input(field, { target: { value: ' Studio Dell ' } });
  await fireEvent.click(screen.getByRole('button', { name: 'Save name' }));
  expect(router.patch).toHaveBeenCalledExactlyOnceWith(
    '/accounts/acct/computers/dev2',
    { control: 'rename', name: 'Studio Dell' },
    expect.any(Object)
  );
  expect(screen.getByLabelText('Name of this device')).toBeInTheDocument();
  router.patch.mock.calls[0][2].onFinish();
  await vi.waitFor(() => expect(screen.queryByLabelText('Name of this device')).not.toBeInTheDocument());
  expect(screen.getByRole('button', { name: 'Show settings for Dell' })).toHaveAttribute('aria-expanded', 'false');
});

test('Escape leaves the name alone', async () => {
  render(Computers, props);
  await fireEvent.click(screen.getByRole('button', { name: "Rename Daniel's Mac" }));
  const field = screen.getByLabelText('Name of this device');
  await fireEvent.input(field, { target: { value: 'Oops' } });
  await fireEvent.keyDown(field, { key: 'Escape' });
  expect(screen.queryByLabelText('Name of this device')).not.toBeInTheDocument();
  expect(router.patch).not.toHaveBeenCalled();
});

test('someone who cannot change a computer gets no pencil', () => {
  render(Computers, { ...props, can_manage: false });
  expect(screen.queryByRole('button', { name: /^Rename/ })).not.toBeInTheDocument();
});
