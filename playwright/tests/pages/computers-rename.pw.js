import { expect, test } from '@playwright/experimental-ct-svelte';
import ComputersHarness from '../../ComputersHarness.svelte';

const volumes = [{ volume: 'darwin-volume:main', access: 'read' }];
const residents = [{ id: 'lume', name: 'Lume', execute: true, desktop: false, volumes }];
const computers = [
  { id: 'dev1', name: 'Omarchidell', paused: false, connected: true, residents },
  { id: 'dev2', name: 'Daniel Mac — disposable APFS acceptance', paused: false, connected: true, residents },
];
const props = { account: { id: 'acct', name: 'Home' }, devices: computers };

async function renameSecond(component, page) {
  await component.getByRole('button', { name: /^Rename Daniel Mac/ }).click();
  await expect(component.getByLabel('Name of this device')).toBeFocused();
  // The card behind the pencil opens its settings on a click; this one must not reach it.
  await expect(component.getByRole('button', { name: /^Hide settings/ })).toHaveCount(0);
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);
}

test('with a mouse, the pencil shows only on the card being pointed at', async ({ mount, page }) => {
  await page.setViewportSize({ width: 1100, height: 900 });
  const component = await mount(ComputersHarness, { props });
  const pencil = component.getByRole('button', { name: 'Rename Omarchidell' });
  await page.mouse.move(0, 0);
  await expect(pencil).toHaveCSS('opacity', '0');
  await component.getByTestId('computer').first().hover();
  await expect(pencil).toHaveCSS('opacity', '1');
  await expect(component.getByRole('button', { name: /^Rename Daniel Mac/ })).toHaveCSS('opacity', '0');
  await page.screenshot({ path: 'tmp/computers-rename-hover.png' });
  await renameSecond(component, page);
  await page.screenshot({ path: 'tmp/computers-rename-editing.png' });
});

test.describe('on a phone', () => {
  test.use({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true });

  test('every pencil is there without hovering, and a tap elsewhere still opens the card', async ({ mount, page }) => {
    const component = await mount(ComputersHarness, { props });
    for (const pencil of await component.getByRole('button', { name: /^Rename/ }).all()) {
      await expect(pencil).toHaveCSS('opacity', '1');
      await expect(pencil).toBeInViewport();
    }
    await page.screenshot({ path: 'tmp/computers-rename-phone.png' });
    await renameSecond(component, page);
    await page.screenshot({ path: 'tmp/computers-rename-phone-editing.png' });
    await component.getByRole('button', { name: 'Cancel renaming' }).tap();
    await component
      .getByTestId('computer')
      .first()
      .tap({ position: { x: 20, y: 90 } });
    await expect(component.getByRole('button', { name: 'Hide settings for Omarchidell' })).toBeVisible();
  });
});
