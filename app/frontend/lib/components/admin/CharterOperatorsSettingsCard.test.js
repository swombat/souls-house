import { fireEvent, render, screen } from '@testing-library/svelte';
import { router } from '@inertiajs/svelte';
import Settings from '../../../pages/admin/settings.svelte';

vi.mock('$lib/use-sync', () => ({ useSync: vi.fn() }));

// The settings page builds its own form data, so a key left out there would
// save nothing.
test('saves the charter operators with the settings form', async () => {
  globalThis.fetch = vi.fn().mockResolvedValue({ ok: false, status: 503 });
  const patch = vi.spyOn(router, 'patch').mockImplementation(() => {});
  const { container } = render(Settings, { setting: { site_name: 'Test House', max_accounts: 30 } });

  const list = 'Ada Lovelace: owns the host';
  await fireEvent.input(screen.getByLabelText('Operators of this host'), { target: { value: list } });
  await fireEvent.submit(container.querySelector('form'));

  expect(patch.mock.calls[0][1].get('setting[charter_operators]')).toBe(list);
  patch.mockRestore();
  delete globalThis.fetch;
});
