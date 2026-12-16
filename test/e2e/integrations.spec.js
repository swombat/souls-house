import { expect, test } from '@playwright/test';

for (const role of ['primary_user', 'secondary_user']) {
  test(`integrations are unified for ${role}`, async ({ page, request }, testInfo) => {
    const runId = `integrations-${role}-${Date.now()}`;
    const response = await request.post('/test/e2e/setup', {
      data: { run_id: runId, resident_dashboard: true, integrations: true, busy_integrations: true },
    });
    expect(response.ok()).toBe(true);
    const setup = await response.json();
    try {
      await page.goto('/login');
      await page.getByLabel(/email/i).fill(setup[role].email);
      await page.getByLabel(/password/i).fill(setup.password);
      await page.getByRole('button', { name: /log in/i }).click();
      await expect(page).not.toHaveURL(/\/login/);
      const base = `/accounts/${setup.account_param}`;
      await page.goto(`${base}/residents/${setup.agents[0].id}/edit?tab=integrations`);
      const add = page.getByRole('link', { name: 'Add integration', exact: true });
      await expect(add).toHaveCount(1);
      await add.click();
      await expect(page).toHaveURL(/\/integrations/);
      await expect(page.getByRole('heading', { name: 'Integrations', exact: true })).toBeVisible();
      await expect(page.getByRole('heading', { name: 'Connect a new integration', exact: true })).toBeVisible();
      await expect(page.getByRole('heading', { name: 'Your integrations', exact: true })).toBeVisible();
      // Each member sees the 18 account connections and their own personal one,
      // not the other person's private repository.
      await expect(page.getByRole('article')).toHaveCount(19);
      const compact = page.getByRole('button', { name: 'Compact', exact: true });
      const expanded = page.getByRole('button', { name: 'Expanded', exact: true });
      await expect(compact).toHaveAttribute('aria-pressed', 'true');
      await expect(expanded).toHaveAttribute('aria-pressed', 'false');
      const shared = page.getByRole('article').filter({ hasText: 'Team files' });
      await expect(shared).toBeVisible();
      // The icon alone does not say which service a row is; the name does.
      await expect(shared).toContainText('Dropbox');
      // Connected integrations come before the picker, each one a compact row
      // that says who has access; the switches open underneath it.
      const existingTop = (await page.getByRole('heading', { name: 'Your integrations', exact: true }).boundingBox()).y;
      const pickerTop = (
        await page.getByRole('heading', { name: 'Connect a new integration', exact: true }).boundingBox()
      ).y;
      expect(existingTop).toBeLessThan(pickerTop);
      await expect(shared.locator('[data-agent-avatar]').first()).toBeVisible();
      expect(await shared.locator('[data-agent-avatar]').count()).toBeGreaterThanOrEqual(4);
      await expect(shared.getByRole('switch')).toHaveCount(0);
      await page.screenshot({ path: testInfo.outputPath(`${role}-desktop-compact.png`), fullPage: true });
      const pickerLink = page.getByRole('link', { name: 'Add an integration', exact: true });
      await expect(pickerLink).toHaveAttribute('href', /#.+/);
      await pickerLink.click();
      await expect(page).toHaveURL(/#.+/);
      await expect(page.getByRole('heading', { name: 'Connect a new integration', exact: true })).toBeInViewport();
      await expanded.click();
      await expect(expanded).toHaveAttribute('aria-pressed', 'true');
      await expect(compact).toHaveAttribute('aria-pressed', 'false');
      await expect(shared.getByTestId('connection-service')).toHaveText('Dropbox');
      await expect(shared.getByTestId('connection-access-summary')).toBeVisible();
      await page.reload();
      await expect(expanded).toHaveAttribute('aria-pressed', 'true');
      await compact.click();
      await page.reload();
      await expect(compact).toHaveAttribute('aria-pressed', 'true');
      await expect(expanded).toHaveAttribute('aria-pressed', 'false');
      const toggle = shared.getByRole('button', { name: /^Show details for Team files/ });
      await expect(toggle).toHaveAttribute('aria-expanded', 'false');
      await toggle.click();
      await expect(shared.getByRole('button', { name: /^Hide details for Team files/ })).toHaveAttribute(
        'aria-expanded',
        'true'
      );
      await expect(shared.getByRole('heading', { name: 'Resident access' })).toBeVisible();
      expect(await shared.getByRole('switch').count()).toBeGreaterThan(0);
      if (role === 'secondary_user') {
        await expect(shared.getByText('Managed by account admins')).toBeVisible();
        await expect(shared.getByRole('button', { name: 'Disconnect' })).toHaveCount(0);
        for (const control of await shared.getByRole('switch').all()) await expect(control).toBeDisabled();
        await expect(page.getByRole('article').filter({ hasText: 'member/project' })).toBeVisible();
      } else {
        await expect(shared.getByRole('button', { name: 'Disconnect' })).toBeVisible();
      }
      await page.getByRole('button', { name: 'User account menu', exact: true }).click();
      // Integrations moved under Account Settings; the menu keeps a single way in.
      await expect(page.getByRole('menuitem', { name: 'Account Settings', exact: true })).toHaveCount(1);
      await expect(page.getByRole('menuitem', { name: 'Integrations', exact: true })).toHaveCount(0);
      await expect(page.getByRole('menuitem', { name: /Personal Services|Account Services/ })).toHaveCount(0);
      await page.keyboard.press('Escape');
      await expect(page.getByRole('menu')).toHaveCount(0);
      await page.screenshot({ path: testInfo.outputPath(`${role}-desktop.png`), fullPage: true });
      await page.setViewportSize({ width: 390, height: 844 });
      await page.screenshot({ path: testInfo.outputPath(`${role}-mobile.png`), fullPage: true });
      // Collapsed, a row is short enough that a phone shows several at once.
      await page.getByRole('button', { name: /^Hide details for Team files/ }).click();
      expect((await shared.boundingBox()).height).toBeLessThan(140);
      await page.screenshot({ path: testInfo.outputPath(`${role}-mobile-collapsed.png`), fullPage: true });
      expect(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth)).toBe(true);
      for (const legacy of ['personal_services', 'services']) {
        await page.goto(`${base}/${legacy}?connect=github`);
        await expect(page).toHaveURL(/\/integrations\?connect=github/);
        await expect(page.getByRole('heading', { name: 'Connect GitHub repository', exact: true })).toBeVisible();
      }
      // #599: the form says what the adapter does. The token's permissions are
      // the authority; the repository only checks that the token works.
      const githubHelp = page.getByTestId('github-token-help');
      await expect(githubHelp).toContainText('only used to check that the token works');
      await expect(githubHelp).toContainText('For several organisations');
      await expect(githubHelp).toContainText('cannot be limited to chosen repositories');
      await expect(githubHelp).not.toContainText('one repository');
      await expect(page.getByLabel('Repository to check')).toBeVisible();
      await expect(page.getByLabel('Personal access token')).toBeVisible();
      await page.screenshot({ path: testInfo.outputPath(`${role}-github-connect.png`), fullPage: true });
      await expect(page.getByLabel('Integration scope')).toHaveCount(0);
      await page.goto(`${base}/integrations?connect=google_workspace`);
      if (role === 'primary_user') {
        await expect(page.getByRole('radio', { name: /Just me/ })).toBeChecked();
        await page.getByRole('radio', { name: /The whole account/ }).check();
        await expect(page.getByRole('radio', { name: /The whole account/ })).toBeChecked();
      } else {
        await expect(page.getByLabel('Integration scope')).toHaveCount(0);
      }
      const connect = page.getByRole('button', { name: /^Connect / });
      const card = await page.locator('.rounded-xl.bg-card').filter({ has: connect }).boundingBox();
      for (const action of [page.getByRole('link', { name: 'Cancel', exact: true }), connect]) {
        const box = await action.boundingBox();
        expect(box.x).toBeGreaterThanOrEqual(card.x);
        expect(box.x + box.width).toBeLessThanOrEqual(card.x + card.width);
      }
      await page.screenshot({ path: testInfo.outputPath(`${role}-connect.png`), fullPage: true });
    } finally {
      expect((await request.post('/test/e2e/cleanup', { data: { run_id: runId } })).ok()).toBe(true);
    }
  });
}
