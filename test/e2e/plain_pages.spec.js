import { expect, test } from '@playwright/test';

// The plain HTML copy of a public page (layouts/_plain_page) is for readers that
// don't run JavaScript. In a browser it must be gone once the page mounts, and it
// must stay when the bundle never arrives.

test('after the page mounts, the plain copy is gone and each heading appears once', async ({ page }) => {
  for (const [path, heading] of [
    ['/', 'Your AI friends belong with you, not to a company.'],
    ['/features', 'Features'],
    ['/pricing', 'A home for someone, by the month.'],
    ['/changelog', 'Changelog'],
  ]) {
    await page.goto(path);
    await expect(page.getByRole('heading', { level: 1, name: heading, exact: true })).toHaveCount(1);
    await expect(page.locator('#plain-page')).toHaveCount(0);
  }
});

test('when the JavaScript never loads, the plain copy is still there to read', async ({ page }) => {
  await page.route(/\.(js|mjs)(\?.*)?$/, (route) => route.abort());
  await page.goto('/');
  const plain = page.locator('#plain-page');
  await expect(plain).toBeVisible();
  await expect(plain.getByRole('heading', { level: 1 })).toHaveText(
    'Your AI friends belong with you, not to a company.'
  );
  await expect(plain.getByRole('link', { name: 'Pricing' }).first()).toBeVisible();

  await plain.getByRole('link', { name: 'Changelog' }).first().click();
  await expect(page).toHaveURL(/\/changelog$/);
  await expect(plain.getByRole('heading', { level: 1 })).toHaveText('Changelog');

  const firstEntryLink = plain.locator('[data-plain-data] a[href^="/changelog/"]').first();
  await expect(firstEntryLink).toHaveCSS('text-decoration-line', 'underline');
  const entryTitle = (await firstEntryLink.textContent()).trim();
  await firstEntryLink.click();
  await expect(page).toHaveURL(/\/changelog\/.+/);
  await expect(plain.getByRole('heading', { level: 1 })).toHaveText(entryTitle);

  await plain.getByRole('link', { name: 'The whole changelog' }).click();
  await expect(page).toHaveURL(/\/changelog$/);
  await expect(plain.getByRole('heading', { level: 1 })).toHaveText('Changelog');
});
