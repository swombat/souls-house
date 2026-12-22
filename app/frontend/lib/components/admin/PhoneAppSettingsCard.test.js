import { fireEvent, render, screen } from '@testing-library/svelte';
import { router } from '@inertiajs/svelte';
import Settings from '../../../pages/admin/settings.svelte';

vi.mock('$lib/use-sync', () => ({ useSync: vi.fn() }));

// The settings page builds its own form data, so a key left out there would
// save nothing.
test('saves the two store addresses with the settings form', async () => {
  globalThis.fetch = vi.fn().mockResolvedValue({ ok: false, status: 503 });
  const patch = vi.spyOn(router, 'patch').mockImplementation(() => {});
  const ios = 'https://apps.apple.com/app/souls-house/id6844099599';
  const { container } = render(Settings, { setting: { site_name: 'Test House', max_accounts: 30, ios_app_url: ios } });

  expect(screen.getByLabelText('App Store address (iPhone and iPad)')).toHaveValue(ios);
  const play = 'https://play.google.com/store/apps/details?id=house.souls.app';
  await fireEvent.input(screen.getByLabelText('Google Play address (Android)'), { target: { value: play } });
  await fireEvent.submit(container.querySelector('form'));

  const sent = patch.mock.calls[0][1];
  expect(sent.get('setting[ios_app_url]')).toBe(ios);
  expect(sent.get('setting[android_app_url]')).toBe(play);
  patch.mockRestore();
  delete globalThis.fetch;
});
