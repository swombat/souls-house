import { expect, test } from '@playwright/test';

test('ownership transfer fragment link strips token, fails closed on stale tab, and completes handover', async ({
  browser,
  request,
}) => {
  const runId = `ownership-transfer-${Date.now()}`;
  const setupResponse = await request.post('/test/e2e/setup', { data: { run_id: runId } });
  expect(setupResponse.ok()).toBe(true);
  const setup = await setupResponse.json();

  const recipientEmail = `e2e-${runId}-recipient@example.com`;
  const context = await browser.newContext();
  try {
    const offerAResponse = await request.post('/test/e2e/ownership_transfer_fixture', {
      data: {
        run_id: runId,
        account_id: setup.account_id,
        recipient_email: recipientEmail,
      },
    });
    expect(offerAResponse.ok()).toBe(true);
    const offerA = await offerAResponse.json();
    expect(offerA.url).toMatch(/^\/ownership-transfers#token=.+/);

    const offerBResponse = await request.post('/test/e2e/ownership_transfer_fixture', {
      data: {
        run_id: runId,
        account_name: 'Second Handover',
        recipient_email: recipientEmail,
      },
    });
    expect(offerBResponse.ok()).toBe(true);
    const offerB = await offerBResponse.json();
    expect(offerB.url).toMatch(/^\/ownership-transfers#token=.+/);

    // Tab A opens Offer A from the emailed #token=... link.
    const tabA = await context.newPage();
    await tabA.goto(offerA.url);
    await expect(tabA.getByText(offerA.account_name).first()).toBeVisible();
    await expect(tabA).toHaveURL(/\/ownership-transfers$/);
    expect(await tabA.evaluate(() => window.location.hash)).toBe('');
    expect(await tabA.evaluate(() => window.location.search)).toBe('');

    // Tab B opens Offer B in the same browser session, replacing the session token.
    const tabB = await context.newPage();
    await tabB.goto(offerB.url);
    await expect(tabB.getByText(offerB.account_name).first()).toBeVisible();
    await expect(tabB).toHaveURL(/\/ownership-transfers$/);
    expect(await tabB.evaluate(() => window.location.hash)).toBe('');

    // Submitting stale Tab A must fail closed and not create a login or transfer ownership.
    await tabA.getByLabel('First name').fill('Stale');
    await tabA.getByLabel('Last name').fill('Recipient');
    await tabA.getByLabel('Password', { exact: true }).fill('password123');
    await tabA.getByLabel('Confirm password').fill('password123');
    await tabA.getByRole('button', { name: 'Create login & continue' }).click();
    await expect(tabA.getByText(/out of date/i).first()).toBeVisible();
    await expect(tabA.getByText(offerB.account_name).first()).toBeVisible();

    // Completing setup and explicit acceptance on the reviewed current offer (Offer B) succeeds.
    await tabB.getByLabel('First name').fill('New');
    await tabB.getByLabel('Last name').fill('Owner');
    await tabB.getByLabel('Password', { exact: true }).fill('password123');
    await tabB.getByLabel('Confirm password').fill('password123');
    await tabB.getByRole('button', { name: 'Create login & continue' }).click();
    await expect(tabB.getByRole('button', { name: `Accept ownership of ${offerB.account_name}` })).toBeVisible();
    await tabB.getByRole('button', { name: `Accept ownership of ${offerB.account_name}` }).click();
    await expect(tabB).toHaveURL(new RegExp(`/accounts/${offerB.account_param}/(chats|residents/new)`));

    // Account A was never transferred.
    const stateResponse = await request.post('/test/e2e/state', {
      data: { run_id: runId, account_id: offerA.account_id },
    });
    expect(stateResponse.ok()).toBe(true);
    const stateA = await stateResponse.json();
    const ownersA = stateA.account.members.filter((m) => m.role === 'owner').map((m) => m.email);
    expect(ownersA).toEqual([setup.primary_user.email]);
  } finally {
    await context.close();
    await request.post('/test/e2e/cleanup', { data: { run_id: runId } });
  }
});
