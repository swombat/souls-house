import { fireEvent, render, screen } from '@testing-library/svelte';
import { router } from '@inertiajs/svelte';
import Settings from '../../../pages/admin/settings.svelte';

vi.mock('$lib/use-sync', () => ({ useSync: vi.fn() }));

// Rendered inside the settings page, whose form is the state the card fills.
function renderCard(setting = {}) {
  return render(Settings, { setting: { site_name: 'Test House', max_accounts: 30, ...setting } });
}

const base = 'https://github.com/swombat/souls-house-companion/releases/download/v0.6.1/';
const release = {
  error: null,
  tag: 'v0.6.1',
  html_url: 'https://github.com/swombat/souls-house-companion/releases/tag/v0.6.1',
  fills: {
    companion_linux_installer: { url: `${base}install-linux.sh`, sha256: 'a'.repeat(64), asset: 'install-linux.sh' },
    companion_windows_arm64: {
      url: `${base}souls-house-companion-v0.6.1-windows-arm64-setup.exe`,
      sha256: 'e'.repeat(64),
      asset: 'souls-house-companion-v0.6.1-windows-arm64-setup.exe',
    },
  },
  unfilled: [
    {
      key: 'companion_linux_arm64',
      asset: 'souls-house-companion-v0.6.1-linux-arm64.tar.gz',
      reason: 'no line in SHA256SUMS',
    },
  ],
  behind: [
    { key: 'companion_mac_early', line: 'Mac early build: page offers v0.4.4; v0.6.1 is published' },
    { key: 'companion_linux_installer', line: 'Linux installer: page offers v0.5.3; v0.6.1 is published' },
  ],
};

function respond(body, ok = true, status = 200) {
  globalThis.fetch = vi.fn().mockResolvedValue({ ok, status, json: async () => body });
}

afterEach(() => {
  delete globalThis.fetch;
});

test('shows which saved downloads are behind and fills only Linux and Windows on request', async () => {
  respond(release);
  renderCard({
    companion_mac_download_url: null,
    companion_mac_early_download_url: 'https://example.com/souls.house-v0.4.4-darwin-arm64.dmg',
    companion_mac_early_download_sha256: 'b'.repeat(64),
    companion_linux_installer_download_url: 'https://example.com/v0.5.3/install-linux.sh',
    companion_linux_installer_download_sha256: 'c'.repeat(64),
  });

  expect(await screen.findByText('Mac early build: page offers v0.4.4; v0.6.1 is published')).toBeVisible();
  expect(screen.getByText('Linux installer: page offers v0.5.3; v0.6.1 is published')).toBeVisible();
  expect(globalThis.fetch).toHaveBeenCalledWith('/admin/settings/companion_release', expect.anything());
  // Reading changes nothing in the form.
  expect(screen.getByLabelText('Linux installer (install-linux.sh) address (https)')).toHaveValue(
    'https://example.com/v0.5.3/install-linux.sh'
  );

  await fireEvent.click(screen.getByRole('button', { name: 'Fill Linux and Windows from v0.6.1' }));

  expect(screen.getByLabelText('Linux installer (install-linux.sh) address (https)')).toHaveValue(
    `${base}install-linux.sh`
  );
  expect(screen.getByLabelText('Windows ARM64 address (https)')).toHaveValue(
    `${base}souls-house-companion-v0.6.1-windows-arm64-setup.exe`
  );
  expect(screen.getByRole('status')).toHaveTextContent('Filled 2 from v0.6.1');
  expect(
    screen.getByText('Not filled, souls-house-companion-v0.6.1-linux-arm64.tar.gz: no line in SHA256SUMS.')
  ).toBeVisible();
  // Neither Mac download moves.
  expect(screen.getByLabelText('Mac download address (https)')).toHaveValue('');
  expect(screen.getByLabelText('Early download address (https)')).toHaveValue(
    'https://example.com/souls.house-v0.4.4-darwin-arm64.dmg'
  );

  // What the admin saves is what was filled; the Mac pair goes back as it was.
  await fireEvent.submit(screen.getByLabelText('Mac download address (https)').closest('form'));
  const [, body] = router.patch.mock.calls.at(-1);
  expect(body.get('setting[companion_linux_installer_download_sha256]')).toBe('a'.repeat(64));
  expect(body.get('setting[companion_windows_arm64_download_sha256]')).toBe('e'.repeat(64));
  expect(body.get('setting[companion_mac_download_url]')).toBe('');
  expect(body.get('setting[companion_mac_early_download_sha256]')).toBe('b'.repeat(64));
});

test('after a successful save it reads the release again and drops the fill notice; a refused save keeps it', async () => {
  respond(release);
  renderCard({ companion_linux_installer_download_url: 'https://example.com/v0.5.3/install-linux.sh' });
  await screen.findByText('Linux installer: page offers v0.5.3; v0.6.1 is published');
  await fireEvent.click(screen.getByRole('button', { name: 'Fill Linux and Windows from v0.6.1' }));
  expect(screen.getByRole('status')).toHaveTextContent('Filled 2 from v0.6.1');

  // Validation refused it: Inertia calls onError, never onSuccess.
  await fireEvent.submit(screen.getByLabelText('Mac download address (https)').closest('form'));
  let [, , options] = router.patch.mock.calls.at(-1);
  options.onFinish?.();
  expect(screen.getByRole('status')).toHaveTextContent('Filled 2 from v0.6.1');
  expect(globalThis.fetch).toHaveBeenCalledTimes(1);

  // Saved: the server now says nothing is behind.
  respond({ ...release, behind: [] });
  await fireEvent.submit(screen.getByLabelText('Mac download address (https)').closest('form'));
  [, , options] = router.patch.mock.calls.at(-1);
  options.onSuccess();
  options.onFinish?.();
  expect(await screen.findByText('Every saved download offers v0.6.1.')).toBeVisible();
  expect(globalThis.fetch).toHaveBeenCalledTimes(1);
  expect(screen.queryByRole('status')).toBeNull();
  expect(screen.queryByText('Linux installer: page offers v0.5.3; v0.6.1 is published')).toBeNull();
});

test('still renders, and says so, when the release cannot be read', async () => {
  respond({ error: "Couldn't read the latest companion release: GitHub answered 503", fills: {}, behind: [] });
  renderCard();

  expect(await screen.findByText("Couldn't read the latest companion release: GitHub answered 503")).toBeVisible();
  expect(screen.queryByRole('button', { name: /Fill Linux and Windows/ })).toBeNull();
  expect(screen.getByRole('button', { name: 'Try again' })).toBeVisible();
  expect(screen.getByLabelText('Mac download address (https)')).toBeVisible();
});

test('a failed request to the house is an error line, not a broken card', async () => {
  globalThis.fetch = vi.fn().mockRejectedValue(new Error('network down'));
  renderCard();

  expect(await screen.findByText("Couldn't read the latest companion release: network down")).toBeVisible();
});
