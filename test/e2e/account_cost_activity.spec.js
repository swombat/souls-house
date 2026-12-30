import { expect, test } from '@playwright/test';

test('costs discover a new home resident and recover corrected usage without health-check report reloads', async ({
  page,
  request,
}, testInfo) => {
  test.setTimeout(120_000);
  const runId = `account-cost-live-${Date.now()}`;
  const response = await request.post('/test/e2e/setup', { data: { run_id: runId } });
  expect(response.ok()).toBe(true);
  const setup = await response.json();
  const mutate = async (operation) => {
    const result = await request.post('/test/e2e/account_cost_fixture', {
      data: { account_id: setup.account_id, operation },
    });
    expect(result.ok()).toBe(true);
    return operation === 'create' ? result.json() : null;
  };
  await page.addInitScript(() => {
    window.__inertiaCostPartials = { inFlight: 0, completed: 0 };
    document.addEventListener('inertia:start', (event) => {
      if (event.detail?.visit?.only?.length) window.__inertiaCostPartials.inFlight += 1;
    });
    document.addEventListener('inertia:finish', (event) => {
      const only = event.detail?.visit?.only;
      if (!only?.length) return;
      window.__inertiaCostPartials.inFlight = Math.max(0, window.__inertiaCostPartials.inFlight - 1);
      if (event.detail.visit.completed && only.includes('cost_report')) {
        window.__inertiaCostPartials.completed += 1;
      }
    });
  });
  // Shorter than the test's own limit, so a reload that never comes is reported as that and cleanup still runs.
  const reloadWait = { timeout: 20_000 };
  const partialReloadState = () =>
    page.evaluate(() => ({ ...(window.__inertiaCostPartials || { inFlight: 0, completed: 0 }) }));

  // Per connection: a page left before its subscriptions were confirmed must not count against the next one.
  let current = { requested: new Set(), confirmed: new Set() };
  const subscriptions = [];
  const hints = [];
  let socket;
  let drop = false;
  await page.routeWebSocket('**/cable', (cable) => {
    socket = cable;
    const connection = { requested: new Set(), confirmed: new Set() };
    current = connection;
    const server = cable.connectToServer();
    cable.onMessage((raw) => {
      const message = JSON.parse(raw);
      if (message.command === 'subscribe' && message.identifier) {
        connection.requested.add(message.identifier);
      } else if (message.command === 'unsubscribe' && message.identifier) {
        connection.requested.delete(message.identifier);
        connection.confirmed.delete(message.identifier);
      }
      server.send(raw);
    });
    server.onMessage((raw) => {
      const message = JSON.parse(raw);
      if (message.identifier) {
        const identifier = JSON.parse(message.identifier);
        if (message.type === 'confirm_subscription') {
          connection.confirmed.add(message.identifier);
          subscriptions.push(identifier.model);
        }
        if (message.message && ['HomeResidentRoster', 'AccountCostActivity'].includes(identifier.model))
          hints.push(message.message);
      }
      if (!drop || !message.message) cable.send(raw);
    });
  });
  const partials = [];
  page.on('request', (req) => {
    const props = (req.headers()['x-inertia-partial-data'] || '').split(',');
    if (props.includes('cost_report')) partials.push(props);
  });
  try {
    await page.goto('/login');
    await page.getByLabel(/email/i).fill(setup.primary_user.email);
    await page.getByLabel(/password/i).fill(setup.password);
    await page.getByRole('button', { name: /log in/i }).click();
    await expect(page).not.toHaveURL(/\/login/);
    await page.goto(`/accounts/${setup.account_param}/costs`);
    await expect
      .poll(() => {
        const models = [...current.confirmed].map((identifier) => JSON.parse(identifier).model);
        return (
          models.includes('HomeResidentRoster') &&
          models.includes('AccountCostActivity') &&
          current.confirmed.size === current.requested.size
        );
      })
      .toBe(true);
    await expect(page.getByText('No estimated interaction costs are available yet.')).toBeVisible();
    await expect
      .poll(async () => {
        const state = await partialReloadState();
        return partials.length > 0 && state.completed > 0 && state.inFlight === 0;
      })
      .toBe(true);

    const beforeCreate = partials.length;
    const completedBeforeCreate = (await partialReloadState()).completed;
    const createReloadResponse = page.waitForResponse((res) => {
      const props = (res.request().headers()['x-inertia-partial-data'] || '').split(',');
      return res.ok() && props.includes('agents') && props.includes('cost_report');
    }, reloadWait);
    const created = await mutate('create');
    const createPayload = await (await createReloadResponse).json();
    expect(createPayload.props.agents).toEqual(expect.arrayContaining([{ id: created.id }]));
    await expect
      .poll(async () => {
        const state = await partialReloadState();
        return state.completed > completedBeforeCreate && state.inFlight === 0;
      })
      .toBe(true);
    await expect(page.getByText('No estimated interaction costs are available yet.')).toBeVisible();
    expect(partials.length).toBeGreaterThan(beforeCreate);
    expect(partials.at(-1)).toEqual(expect.arrayContaining(['agents', 'cost_report']));

    const beforeFinish = partials.length;
    const completedBeforeFinish = (await partialReloadState()).completed;
    const finishReloadResponse = page.waitForResponse((res) => {
      const props = (res.request().headers()['x-inertia-partial-data'] || '').split(',');
      return res.ok() && props.includes('cost_report');
    }, reloadWait);
    await mutate('finish');
    const finishPayload = await (await finishReloadResponse).json();
    expect(finishPayload.props.cost_report?.total_amount_usd).toBeTruthy();
    await expect
      .poll(async () => {
        const state = await partialReloadState();
        return state.completed > completedBeforeFinish && state.inFlight === 0;
      })
      .toBe(true);
    await expect(page.locator('thead th').filter({ hasText: /^Live cost resident$/ })).toBeVisible();
    await expect(page.getByText('≈$61.00').first()).toBeVisible();
    expect(partials.length - beforeFinish).toBeGreaterThanOrEqual(1);
    expect(partials.length - beforeFinish).toBeLessThanOrEqual(2);
    for (const props of partials.slice(beforeFinish)) expect(props).toEqual(['cost_report']);
    expect(subscriptions).not.toContain('Agent');
    expect(hints.length).toBeGreaterThanOrEqual(2);
    for (const hint of hints) expect(hint).toEqual({ action: 'refresh' });

    const beforeHealth = partials.length;
    await mutate('health');
    await page.waitForTimeout(900); // negative assertion beyond the shared debounce
    expect(partials).toHaveLength(beforeHealth);
    const total = page
      .getByText('Estimated API-key account cost to date', { exact: true })
      .locator('..')
      .locator('.text-2xl');
    const previous = await total.textContent();
    drop = true;
    await mutate('correct_usage');
    socket.close({ code: 1012, reason: 'Synthetic cost-marker reconnect' });
    await expect(total).not.toHaveText(previous, { timeout: 20_000 });
    drop = false;
    await expect(page.locator('thead th').filter({ hasText: /^Live cost resident$/ })).toBeVisible();
    await page.screenshot({ path: testInfo.outputPath('account-cost-live.png'), fullPage: true });
  } finally {
    expect((await request.post('/test/e2e/cleanup', { data: { run_id: runId } })).ok()).toBe(true);
  }
});
