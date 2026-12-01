import { expect, test } from '@playwright/test';

test('signup page shows plain house copy without horizontal overflow on desktop and phone', async ({
  page,
}, testInfo) => {
  await page.setViewportSize({ width: 1280, height: 800 });
  await page.goto('/signup');

  await expect(page.getByRole('heading', { name: 'Sign up' })).toBeVisible();
  await expect(page.getByText(/personal workspace/i)).toHaveCount(0);
  await expect(page.getByTestId('signup-trial-note').or(page.getByTestId('signup-house-note'))).toBeVisible();

  const desktopOverflow = await page.evaluate(() => document.documentElement.scrollWidth > window.innerWidth);
  expect(desktopOverflow).toBe(false);
  await page.screenshot({ path: testInfo.outputPath('signup-desktop.png'), fullPage: true });

  await page.setViewportSize({ width: 390, height: 844 });
  const phoneOverflow = await page.evaluate(() => document.documentElement.scrollWidth > window.innerWidth);
  expect(phoneOverflow).toBe(false);
  await page.screenshot({ path: testInfo.outputPath('signup-phone.png'), fullPage: true });
});
