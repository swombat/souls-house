import { expect, test } from '@playwright/test';

test('the Costs tab shows what woke the resident', async ({ page, request }, testInfo) => {
  const runId = `wake-sources-${Date.now()}`;
  const response = await request.post('/test/e2e/setup', { data: { run_id: runId, wake_sources: true } });
  expect(response.ok()).toBe(true);
  const setup = await response.json();
  try {
    await page.goto('/login');
    await page.getByLabel(/email/i).fill(setup.primary_user.email);
    await page.getByLabel(/password/i).fill(setup.password);
    await page.getByRole('button', { name: /log in/i }).click();
    await expect(page).not.toHaveURL(/\/login/);
    await page.goto(`${setup.agents[0].edit_url}?tab=costs`);
    const table = page.getByRole('region', { name: 'What woke it' });
    await expect(table).toBeVisible();
    await expect(table.locator('[data-wake-source="person"]')).toContainText('3');
    await expect(table.locator('[data-wake-source="own_schedule"]')).toContainText('API-equivalent (subscription)');
    await expect(table.locator('[data-wake-source="own_schedule"]')).toContainText('1 run without a price');
    await expect(table.locator('[data-wake-source="total"]')).toContainText('12');
    await table.screenshot({ path: testInfo.outputPath('wake-sources-desktop.png') });
    await page.setViewportSize({ width: 390, height: 844 });
    await expect(table).toBeVisible();
    expect(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth)).toBe(true);
    await table.screenshot({ path: testInfo.outputPath('wake-sources-mobile.png') });
  } finally {
    expect((await request.post('/test/e2e/cleanup', { data: { run_id: runId } })).ok()).toBe(true);
  }
});
