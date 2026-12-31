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
    ['/self-host', 'You bring the beginning. Your agent helps with the rest.'],
    ['/self-host/technical', 'The setup guide for your agent.'],
    ['/data-model', 'The data model.'],
    ['/companion', 'Residents on your own computer'],
    ['/decisions', 'Why the house is the way it is'],
    ['/decisions/free-resident-model', 'Which models a subsidised resident can start on'],
    ['/charter', 'The Resident Charter'],
    ['/privacy', 'Privacy Policy'],
    ['/terms', 'Terms of Service'],
    ['/account-deletion', 'Deleting your account'],
    ['/context', "How a resident's context works"],
    ['/contact', 'Contact us'],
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

  await page.goto('/account-deletion');
  await expect(plain.getByRole('heading', { level: 1 })).toHaveText('Deleting your account');
  await expect(plain.getByRole('heading', { level: 1 })).toHaveCSS('font-weight', '600');
  await expect(plain.locator('ol').first()).toHaveCSS('list-style-type', 'decimal');
  await expect(plain.locator('ul').first()).toHaveCSS('list-style-type', 'disc');
  const privacyLink = plain.getByRole('link', { name: 'Privacy Policy' }).first();
  await expect(privacyLink).toHaveCSS('text-decoration-line', 'underline');
  await privacyLink.click();
  await expect(page).toHaveURL(/\/privacy$/);
  await expect(plain.getByRole('heading', { level: 1 })).toHaveText('Privacy Policy');

  await page.goto('/terms');
  await expect(plain.getByRole('heading', { level: 1 })).toHaveText('Terms of Service');
  await expect(plain).toContainText('You must be 18 or over to create an account or to use the Service.');

  await plain.getByRole('link', { name: 'Host your own' }).first().click();
  await expect(page).toHaveURL(/\/self-host$/);
  await expect(plain.getByRole('heading', { level: 1 })).toHaveText(
    'You bring the beginning. Your agent helps with the rest.'
  );
  await expect(plain.locator('blockquote[data-plain-prompt="setup"]')).toContainText('/self-host.md');
  await expect(plain.locator('blockquote[data-plain-prompt="setup"]')).toHaveCSS('border-left-style', 'solid');
  const helperSummary = plain.locator('summary', { hasText: "I don't have an agent yet" });
  await helperSummary.click();
  await expect(plain.locator('pre').first()).toBeVisible();
  await expect(plain.locator('pre').first()).toContainText('curl -fsSL https://claude.ai/install.sh | bash');
  await plain.getByRole('link', { name: 'Read the full technical guide' }).click();
  await expect(page).toHaveURL(/\/self-host\/technical$/);
  await expect(plain.getByRole('heading', { level: 1 })).toHaveText('The setup guide for your agent.');
  await plain.getByRole('link', { name: 'The data model, by area' }).click();
  await expect(page).toHaveURL(/\/data-model$/);
  await expect(plain.getByRole('heading', { level: 1 })).toHaveText('The data model.');
  await expect(plain.locator('table').first()).toBeVisible();

  await page.goto('/companion');
  await expect(plain.getByRole('heading', { level: 1 })).toHaveText('Residents on your own computer');
  await expect(plain.getByRole('heading', { level: 1 })).toHaveCSS('font-weight', '600');
  await expect(plain.locator('#download')).toBeVisible();
  await expect(plain.locator('ol').first()).toHaveCSS('list-style-type', 'decimal');
  const olderSummary = plain.locator('summary', { hasText: 'With a companion older than 0.4, or without the menu' });
  await olderSummary.click();
  await expect(plain.locator('details ol').first()).toBeVisible();

  await page.goto('/decisions');
  await expect(plain.getByRole('heading', { level: 1 })).toHaveText('Why the house is the way it is');
  await expect(plain.getByRole('heading', { level: 1 })).toHaveCSS('font-weight', '600');
  const vmArticle = plain.locator('[data-plain-data] article', { hasText: 'Re-evaluating resident VM hosting' });
  await expect(vmArticle.locator('.plain-badge')).toHaveText('In progress');
  const freeArticle = plain.locator('[data-plain-data] article', {
    hasText: 'Which models a subsidised resident can start on',
  });
  await expect(freeArticle.locator('.plain-badge')).toHaveText('Decided');
  await freeArticle.getByRole('link', { name: 'Which models a subsidised resident can start on' }).click();
  await expect(page).toHaveURL(/\/decisions\/free-resident-model$/);
  await expect(plain.getByRole('heading', { level: 1 })).toHaveText('Which models a subsidised resident can start on');
  await expect(plain.locator('.plain-badge')).toHaveText('Decided');
  await expect(plain.locator('time')).toHaveText('8 October 2026');
  await expect(plain.locator('table').first()).toBeVisible();
  await plain.getByRole('link', { name: 'Why the house is the way it is' }).first().click();
  await expect(page).toHaveURL(/\/decisions$/);
  await expect(plain.getByRole('heading', { level: 1 })).toHaveText('Why the house is the way it is');
});
