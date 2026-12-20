import { test, expect } from '@playwright/experimental-ct-svelte';
import Settings from '../../app/frontend/pages/admin/settings.svelte';

test('site settings shows the saved witness switch and lets an admin stage a change', async ({ mount }) => {
  const component = await mount(Settings, { props: { setting: { resident_witness_enabled: true } } });
  const control = component.getByRole('switch', { name: 'Resident file witness service' });
  await expect(control).toBeChecked();
  await expect(control).toHaveAccessibleDescription(/does not enroll any files/);
  await control.locator('..').screenshot({ path: 'tmp/resident-witness-setting.png' });
  await control.click();
  await expect(control).not.toBeChecked();
});
