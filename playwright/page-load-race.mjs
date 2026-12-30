// From the repo root: node_modules/.bin/vite build && node playwright/page-load-race.mjs
// Stub Rails, not Inertia or Vite: serve the production files and lose only the destination JS.
import { chromium, expect } from '@playwright/test';
import { readFileSync } from 'node:fs';
import assert from 'node:assert/strict';
const manifest = JSON.parse(readFileSync('public/vite/.vite/manifest.json'));
const entry = manifest['entrypoints/inertia.js'].file;
const target = '/vite/' + manifest['pages/registrations/new.svelte'].file;
const browser = await chromium.launch();
try {
  for (const [failures, plain] of [
    [0, false],
    [1, false],
    [2, false],
    [2, true],
  ]) {
    const page = await browser.newPage();
    page.setDefaultTimeout(5000);
    const docs = [],
      visits = [];
    let attempts = 0;
    await page.route('**/*', (route) => {
      const req = route.request();
      const { pathname, origin } = new URL(req.url());
      if (origin !== 'https://race.test') return route.abort();
      if (pathname === target && ++attempts <= failures) {
        console.log('404', pathname, page.url());
        return route.fulfill({ status: 404, body: 'Gone' });
      }
      if (pathname.startsWith('/vite/assets/')) return route.fulfill({ path: 'public' + pathname });
      if (!['/check-email', '/signup'].includes(pathname)) return route.abort();
      const json = {
        component: pathname === '/signup' ? 'registrations/new' : 'registrations/check_email',
        props: { email: null, errors: {} },
        url: pathname,
        version: 'v1',
      };
      if (req.headers()['x-inertia']) {
        visits.push(pathname);
        return route.fulfill({ json, headers: { 'X-Inertia': 'true' } });
      }
      docs.push(pathname);
      if (docs.length > 3) return route.abort();
      return route.fulfill({
        contentType: 'text/html',
        body: `<!DOCTYPE html>
        ${plain ? '<div id="plain-page">Readable text</div>' : ''}<div id="app" data-page='${JSON.stringify(json)}'></div>
        <script type="module" src="/vite/${entry}"></script>`,
      });
    });
    await page.goto('https://race.test/check-email');
    await page.getByText('Try with a different email').click();
    if (failures === 2) {
      const reload = page.getByRole('button', { name: /reload/i });
      await expect.poll(() => attempts).toBe(2);
      // Observe a quiet interval after the second failure, before any manual recovery.
      await page.waitForTimeout(1000);
      await expect(plain ? page.getByText('Readable text') : reload).toBeVisible();
      assert.deepEqual(docs, ['/check-email', '/signup']);
      assert.equal(attempts, 2);
      if (plain) await page.reload();
      else await reload.click();
    }
    await expect(page.locator('input[type=email]').first()).toBeVisible();
    await expect(page.locator('#plain-page')).toHaveCount(0);
    assert.deepEqual(visits, ['/signup']);
    assert.deepEqual(docs, ['/check-email', ...Array(failures).fill('/signup')]);
    assert.equal(attempts, failures + 1);
    assert.equal(await page.evaluate(() => sessionStorage.getItem('page-load-retried')), null);
    console.log({ failures, plain, docs, visits, attempts });
    await page.close();
  }
} finally {
  await browser.close();
}
