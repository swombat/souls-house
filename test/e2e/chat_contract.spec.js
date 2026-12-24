import { expect, test } from '@playwright/test';

async function login(page, user, password) {
  await page.goto('/login');
  await page.getByLabel(/email/i).fill(user.email);
  await page.getByLabel(/password/i).fill(password);
  await page.getByRole('button', { name: /sign in|log in/i }).click();
  await expect(page).not.toHaveURL(/\/login/);
}

async function setupRun(request) {
  const runId = `${Date.now()}-${Math.random().toString(36).slice(2)}`;
  const response = await request.post('/test/e2e/setup', { data: { run_id: runId } });
  expect(response.ok()).toBe(true);
  return response.json();
}

async function cleanupRun(request, runId) {
  await request.post('/test/e2e/cleanup', { data: { run_id: runId } });
}

async function getRunState(request, runId) {
  const response = await request.post('/test/e2e/state', { data: { run_id: runId } });
  expect(response.ok()).toBe(true);
  return response.json();
}

async function startGroupChat(page, accountId, firstMessage) {
  await page.goto(`/accounts/${accountId}/chats`);
  await expect(page.getByRole('heading', { name: 'New Chat' })).toBeVisible();

  const chatForm = page.locator('main');
  // All available residents are selected by default, summarised on one line until Change.
  await expect(chatForm.getByTestId('participant-summary')).toHaveText(/^All \d+ residents$/);
  await chatForm.getByRole('button', { name: 'Change' }).click();
  await expect(chatForm.getByRole('button', { name: /E2E Researcher/i })).toBeVisible();
  await expect(chatForm.getByRole('button', { name: /E2E Critic/i })).toBeVisible();
  await expect(chatForm.getByRole('button', { name: /E2E Paused Fork/i })).toBeVisible();
  await expect(chatForm.getByRole('button', { name: /E2E Inactive Fork/i })).toBeHidden();
  await expect(chatForm.getByRole('button', { name: /^Model$/i })).toBeHidden();
  await expect(page.getByLabel(/allow web access/i)).toBeHidden();

  const composer = page.locator('main textarea').last();
  await composer.fill(firstMessage);
  await page.locator('main button').last().click();

  await expect(page).toHaveURL(/\/accounts\/[^/]+\/chats\/[^/]+$/);
  await expect(page.getByText(firstMessage)).toBeVisible();

  return page.url().split('/').pop();
}

test.describe('browser contracts', () => {
  let setup;

  test('live activity survives replies, minimises at completion and expands after reload', async ({
    page,
    request,
  }, testInfo) => {
    await login(page, setup.primary_user, setup.password);
    const fixtureResponse = await request.post('/test/e2e/conversation_fixture', {
      data: { account_id: setup.account_id, count: 1 },
    });
    const fixture = await fixtureResponse.json();
    await page.goto(`/accounts/${setup.account_id}/chats/${fixture.chat_id}`);
    const started = await request.post('/test/e2e/runtime_activity', { data: { chat_id: fixture.chat_id } });
    const run = await started.json();
    const card = page.getByTestId('runtime-activity-card').filter({ hasText: 'E2E Researcher' });
    await expect(card).toBeVisible();
    // Tool activity without shared narration stays collapsed until requested.
    await expect(card.locator('details')).not.toHaveAttribute('open', '');
    await card.locator('summary').click();
    await expect(card.locator('details')).toHaveAttribute('open', '');
    await card.getByRole('button', { name: 'Show commands' }).click();
    await expect(card.getByText('grep -n runtime app/services/agent_dispatch.rb…')).toBeVisible();
    await request.post('/test/e2e/runtime_activity', {
      data: { chat_id: fixture.chat_id, runtime_run_id: run.runtime_run_id, complete: true },
    });
    await expect(page.getByText('Synthetic work is complete.')).toBeVisible();
    await expect(card).toBeVisible();
    await expect(card.locator('details')).not.toHaveAttribute('open', '');
    await card.locator('summary').click();
    await expect(card.locator('details')).toHaveAttribute('open', '');
    await expect(card.getByText('Runtime started', { exact: true })).toBeVisible();
    await expect(card.getByText('grep -n runtime app/services/agent_dispatch.rb', { exact: true })).toBeVisible();
    await page.reload();
    await expect(card).toBeVisible();
    await expect(card.locator('details')).not.toHaveAttribute('open', '');
    await card.locator('summary').click();
    await card.getByRole('button', { name: 'Show commands' }).click();
    await expect(card.getByText('Runtime started', { exact: true })).toBeVisible();
    await expect(card.getByText('grep -n runtime app/services/agent_dispatch.rb', { exact: true })).toBeVisible();
    await page.setViewportSize({ width: 390, height: 844 });
    await card.scrollIntoViewIfNeeded();
    await page.screenshot({ path: testInfo.outputPath('activity-mobile-expanded.png') });
    await card.locator('summary').focus();
    await page.keyboard.press('Enter');
    await expect(card.locator('details')).not.toHaveAttribute('open', '');
    await page.screenshot({ path: testInfo.outputPath('activity-mobile-minimised.png') });
  });

  test.beforeEach(async ({ request }) => {
    setup = await setupRun(request);
  });

  test('activity polling recovers a finished reply when websocket notifications are missed', async ({
    page,
    request,
  }) => {
    let dropNotifications = false;
    await page.routeWebSocket('**/cable', (socket) => {
      const server = socket.connectToServer();
      server.onMessage((message) => {
        // Lose invalidations, not the connection's handshake or keepalive.
        if (!dropNotifications || !JSON.parse(message).message) socket.send(message);
      });
    });
    await login(page, setup.primary_user, setup.password);
    const response = await request.post('/test/e2e/conversation_fixture', {
      data: { account_id: setup.account_id, count: 1 },
    });
    const fixture = await response.json();
    const started = await request.post('/test/e2e/runtime_activity', { data: { chat_id: fixture.chat_id } });
    const run = await started.json();
    await page.goto(`/accounts/${setup.account_id}/chats/${fixture.chat_id}`);
    const card = page.getByTestId('runtime-activity-card').filter({ hasText: 'E2E Researcher' });
    await expect(card.getByTestId('runtime-stage-announcement')).toHaveText('E2E Researcher is working');
    // Let initial subscription reconciliation settle before losing notifications.
    await page.waitForLoadState('networkidle');

    dropNotifications = true;
    const completed = await request.post('/test/e2e/runtime_activity', {
      data: { chat_id: fixture.chat_id, runtime_run_id: run.runtime_run_id, complete: true },
    });
    expect(completed.ok()).toBe(true);
    await expect(card.getByTestId('runtime-stage-announcement')).toHaveText('E2E Researcher finished');
    await expect(card.getByText(/1 reply posted/)).toBeVisible();
    // A finished card is not enough: the actual posted message must converge too.
    await expect(page.getByText('Synthetic work is complete.', { exact: true })).toBeVisible();
  });

  test('narration hides commands until expanded, including after reload', async ({ page, request }) => {
    await login(page, setup.primary_user, setup.password);
    const response = await request.post('/test/e2e/conversation_fixture', {
      data: { account_id: setup.account_id, count: 1 },
    });
    const fixture = await response.json();
    await page.goto(`/accounts/${setup.account_id}/chats/${fixture.chat_id}`);
    const started = await request.post('/test/e2e/runtime_activity', {
      data: { chat_id: fixture.chat_id, narration: true },
    });
    const run = await started.json();
    const card = page.getByTestId('runtime-activity-card').filter({ hasText: 'E2E Researcher' });
    await expect(card.getByText('Checking the runtime configuration.').first()).toBeVisible();
    await expect(card.getByText('grep -n runtime app/services/agent_dispatch.rb…')).toBeHidden();
    const toggle = card.getByRole('button', { name: 'Show commands' });
    await toggle.focus();
    await page.keyboard.press('Enter');
    await expect(card.getByText('grep -n runtime app/services/agent_dispatch.rb…')).toBeVisible();
    await card.getByRole('button', { name: 'Hide commands' }).click();
    await request.post('/test/e2e/runtime_activity', {
      data: { chat_id: fixture.chat_id, runtime_run_id: run.runtime_run_id, complete: true },
    });
    await expect(card.locator('details')).not.toHaveAttribute('open', '');
    await page.reload();
    await card.locator('summary').click();
    await expect(card.getByText('Checking the runtime configuration.').first()).toBeVisible();
    await expect(card.getByText('grep -n runtime app/services/agent_dispatch.rb', { exact: true })).toBeHidden();
    await page.setViewportSize({ width: 390, height: 844 });
    await card.getByRole('button', { name: 'Show commands' }).click();
    await expect(card.getByText('grep -n runtime app/services/agent_dispatch.rb', { exact: true })).toBeVisible();
  });

  test.afterEach(async ({ request }) => {
    await cleanupRun(request, setup.run_id);
  });

  test('missing resident credentials open setup dialog for single and all triggers', async ({
    page,
    request,
  }, testInfo) => {
    await login(page, setup.primary_user, setup.password);
    const response = await request.post('/test/e2e/conversation_fixture', {
      data: { account_id: setup.account_id, count: 1 },
    });
    const fixture = await response.json();
    await page.goto(`/accounts/${setup.account_id}/chats/${fixture.chat_id}`);
    const rejected = page.waitForResponse(
      (res) => res.url().includes('/agent_trigger') && res.request().method() === 'POST'
    );
    await page.getByRole('button', { name: 'E2E Researcher', exact: true }).click();
    expect((await rejected).status()).toBe(422);
    const dialog = page.getByRole('dialog');
    await expect(dialog).toContainText('Set up resident credentials');
    await expect(dialog).toContainText('Edit the resident and set up credentials');
    await expect(dialog.getByRole('link', { name: 'Edit E2E Researcher' })).toHaveAttribute(
      'href',
      setup.agents[0].edit_url
    );
    await expect(dialog.getByRole('link', { name: 'Edit E2E Critic' })).toHaveCount(0);
    await page.screenshot({ path: testInfo.outputPath('missing-credentials-desktop.png') });
    await dialog.getByRole('button', { name: 'Not now' }).click();
    await expect(page.getByRole('button', { name: 'E2E Researcher', exact: true })).toBeEnabled();
    await page.getByRole('button', { name: 'Ask All', exact: true }).click();
    await expect(dialog.getByRole('link', { name: 'Edit E2E Researcher' })).toBeVisible();
    await expect(dialog.getByRole('link', { name: 'Edit E2E Critic' })).toBeVisible();
    await page.setViewportSize({ width: 390, height: 844 });
    await expect(dialog.getByRole('link', { name: 'Edit E2E Researcher' })).toBeVisible();
    await page.screenshot({ path: testInfo.outputPath('missing-credentials-mobile.png') });
    await dialog.getByRole('link', { name: 'Edit E2E Researcher' }).click();
    await expect(page).toHaveURL(new RegExp(setup.agents[0].edit_url + '$'));
  });

  test('user can log in, create a multi-agent chat, and see deterministic thinking output', async ({
    page,
    request,
  }) => {
    await login(page, setup.primary_user, setup.password);
    const chatId = await startGroupChat(page, setup.account_id, 'Please compare the two test agents.');

    const stateResponse = await request.post('/test/e2e/state', {
      data: { run_id: setup.run_id, account_id: setup.account_id },
    });
    expect(stateResponse.ok()).toBe(true);
    const state = await stateResponse.json();
    expect(state.account.chats).toContainEqual(
      expect.objectContaining({
        id: chatId,
        manual_responses: true,
        web_access: false,
        agent_names: expect.arrayContaining(['E2E Researcher', 'E2E Critic']),
      })
    );
    expect(state.account.chats.find((chat) => chat.id === chatId).agent_names).not.toContain('E2E Paused Fork');

    const response = await request.post('/test/e2e/assistant_message', {
      data: {
        chat_id: chatId,
        thinking: 'I will compare both deterministic test agents before answering.',
        content: 'The researcher gathers context; the critic checks assumptions.',
      },
    });
    expect(response.ok()).toBe(true);

    await page.reload();
    await expect(page.getByText('The researcher gathers context; the critic checks assumptions.')).toBeVisible();
    await expect(page.getByText(/I will compare both deterministic test agents/)).toBeVisible();
  });

  test('agent image attachments render as thumbnails and open the lightbox', async ({ page, request }) => {
    await login(page, setup.primary_user, setup.password);
    const chatId = await startGroupChat(page, setup.account_id, 'Please make a small test image.');

    const response = await request.post('/test/e2e/assistant_message', {
      data: {
        chat_id: chatId,
        content: 'Here is the generated image.',
        attach_image: true,
      },
    });
    expect(response.ok()).toBe(true);

    await page.reload();
    await expect(page.getByText('Here is the generated image.')).toBeVisible();
    const thumbnail = page.getByRole('img', { name: 'agent-generated-image.png' }).first();
    await expect(thumbnail).toBeVisible();
    await thumbnail.click();

    await expect(page.getByText('View full size original')).toBeVisible();
    await expect(page.getByTitle('Download original')).toHaveAttribute('href', /rails\/active_storage/);
    const lightboxImage = page.getByRole('img', { name: 'agent-generated-image.png' }).last();
    await expect(lightboxImage).toBeVisible();

    // The native apps' WebViews have page zoom off, so the image zooms itself.
    const zoomFrame = page.getByTestId('image-lightbox-zoom');
    await expect(zoomFrame).toHaveAttribute('data-vaul-no-drag', '');
    await expect(zoomFrame).toHaveCSS('touch-action', 'none');
    await lightboxImage.dblclick();
    await expect(zoomFrame).toHaveAttribute('data-zoomed', 'true');
    await expect(lightboxImage).toHaveAttribute('style', /scale\(2\.5\)/);
    await expect(page.getByText('View full size original')).toBeVisible();
    await lightboxImage.dblclick();
    await expect(zoomFrame).toHaveAttribute('data-zoomed', 'false');
  });

  test('the lightbox steps through the images of one post', async ({ page, request }, testInfo) => {
    await login(page, setup.primary_user, setup.password);
    const chatId = await startGroupChat(page, setup.account_id, 'Please make two test images.');
    const post = (data) => request.post('/test/e2e/assistant_message', { data: { chat_id: chatId, ...data } });
    expect((await post({ content: 'Two images.', attach_image: true, attach_second_image: true })).ok()).toBe(true);
    expect((await post({ content: 'Another post.', attach_image: true })).ok()).toBe(true);

    await page.reload();
    await expect(page.getByText('Another post.')).toBeVisible();
    await page.getByRole('img', { name: 'agent-generated-image.png' }).first().click();

    const position = page.getByTestId('image-lightbox-position');
    const shown = page.getByTestId('image-lightbox-zoom').getByRole('img');
    const previous = page.getByRole('button', { name: 'Previous image' });
    const next = page.getByRole('button', { name: 'Next image' });
    await expect(position).toHaveText('1 of 2');
    await expect(previous).toHaveAttribute('aria-disabled', 'true');

    await page.keyboard.press('ArrowRight');
    await expect(position).toHaveText('2 of 2');
    await expect(shown).toHaveAttribute('alt', 'second-image.jpg');
    await page.screenshot({ path: testInfo.outputPath('lightbox-desktop.png') });
    // The next post's image is not reached.
    await page.keyboard.press('ArrowRight');
    await expect(position).toHaveText('2 of 2');
    await page.keyboard.press('ArrowLeft');
    await expect(position).toHaveText('1 of 2');

    await page.setViewportSize({ width: 390, height: 844 });
    await next.click();
    await expect(position).toHaveText('2 of 2');
    // Focus is on the button that just reached its end; the keys still work.
    await page.keyboard.press('ArrowLeft');
    await expect(position).toHaveText('1 of 2');
    await next.click();
    await shown.dblclick();
    await expect(page.getByTestId('image-lightbox-zoom')).toHaveAttribute('data-zoomed', 'true');
    await previous.click();
    await expect(page.getByTestId('image-lightbox-zoom')).toHaveAttribute('data-zoomed', 'false');
    await expect(shown).toHaveAttribute('alt', 'agent-generated-image.png');
    await page.screenshot({ path: testInfo.outputPath('lightbox-mobile.png') });
    await page.keyboard.press('Escape');
    await expect(position).toHaveCount(0);

    // A post with one image has nothing to step through.
    await page.getByRole('img', { name: 'agent-generated-image.png' }).last().click();
    await expect(page.getByText('View full size original')).toBeVisible();
    await expect(next).toHaveCount(0);
  });

  test('resident cards show memory counts instead of token budgets on desktop and mobile', async ({
    page,
  }, testInfo) => {
    await login(page, setup.primary_user, setup.password);
    await page.goto(`/accounts/${setup.account_id}/residents`);
    await expect(page.getByLabel('Mnemodyne nodes / connections', { exact: true })).toHaveCount(3);
    await page.getByRole('checkbox', { name: 'Show disabled' }).check();
    await expect(page.getByLabel('Mnemodyne nodes / connections', { exact: true })).toHaveCount(4);
    await expect(page.getByLabel('Journal entries', { exact: true })).toHaveCount(4);
    await expect(page.getByText('Core:', { exact: true })).toHaveCount(0);
    await expect(page.getByText('Inactive:', { exact: true })).toHaveCount(0);
    await expect(page.getByLabel('Mnemodyne nodes / connections', { exact: true }).first().locator('..')).toContainText(
      '0 / 0'
    );
    await page.screenshot({ path: testInfo.outputPath('resident-memory-counts-desktop.png'), fullPage: true });
    await page.setViewportSize({ width: 390, height: 844 });
    expect(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth)).toBe(true);
    await page.screenshot({ path: testInfo.outputPath('resident-memory-counts-mobile.png'), fullPage: true });
  });

  test('existing harness residents have no promotion or inline tool controls', async ({ page }) => {
    await login(page, setup.primary_user, setup.password);
    const agentId = setup.agents[0].id;

    const response = await page.goto(`/accounts/${setup.account_id}/residents/${agentId}/promote`);
    expect(response.status()).toBe(404);
    await page.goto(setup.agents[0].edit_url);
    await page.getByRole('button', { name: 'Settings', exact: true }).click();
    await expect(page.getByText('Tools & Capabilities')).toBeHidden();
    await expect(page.getByRole('button', { name: /Promote to sandbox/ })).toBeHidden();
  });

  test('deprecated residents can be revealed but are unavailable and cannot be promoted', async ({ page, request }) => {
    const response = await request.post('/test/e2e/setup', {
      data: { run_id: setup.run_id, deprecated: true },
    });
    expect(response.ok()).toBe(true);
    setup = await response.json();
    await login(page, setup.primary_user, setup.password);
    await page.goto(`/accounts/${setup.account_id}/residents`);
    await expect(page.getByText('Deprecated · Unavailable', { exact: true })).toHaveCount(0);
    await page.getByRole('checkbox', { name: 'Show disabled' }).check();
    await expect(page.getByText('Deprecated · Unavailable', { exact: true })).toHaveCount(4);
    await page.goto(setup.agents[0].edit_url);
    // Hosting is site-admin only; the owner learns about deprecation on Settings.
    await expect(page.getByRole('button', { name: 'Hosting', exact: true })).toBeHidden();
    await page.getByRole('button', { name: 'Settings', exact: true }).click();
    await expect(page.getByText(/has no supported harness and cannot respond/)).toBeVisible();
    await expect(page.getByRole('button', { name: /Promote/ })).toBeHidden();
    await page.goto(`/accounts/${setup.account_id}/chats`);
    await expect(page).toHaveURL(/\/residents\/new$/);
  });

  test('agent navigation is direct and the Field replaces the whiteboards menu item', async ({ page }) => {
    await login(page, setup.primary_user, setup.password);

    await page.goto(`/accounts/${setup.empty_account_id}/chats`);
    const accountMenu = page.getByRole('button', { name: 'User account menu' });
    await accountMenu.click();
    await expect(page.getByRole('menuitem', { name: 'Whiteboards' })).toBeHidden();
    await page.keyboard.press('Escape');

    await accountMenu.click();
    // Account switching is a drill-down panel inside the one menu, opened by selecting the current account.
    await page.getByRole('menuitem', { name: /^Account(?! Settings)/ }).click();
    await page.getByRole('menuitem', { name: `E2E ${setup.run_id} Team`, exact: true }).click();
    await expect(page).toHaveURL(/\/accounts\/[^/]+\/chats$/);
    const switchedAccountId = new URL(page.url()).pathname.split('/')[2];

    await expect(page.locator('nav').getByRole('link', { name: 'Documentation', exact: true })).toBeHidden();
    await expect(page.locator('nav').getByRole('link', { name: 'About', exact: true })).toBeHidden();
    const agentsLink = page.locator('nav').getByRole('link', { name: 'Residents', exact: true });
    await expect(agentsLink).toHaveAttribute('href', new RegExp(`/accounts/${switchedAccountId}/residents$`));
    await agentsLink.click();
    await expect(page).toHaveURL(`/accounts/${switchedAccountId}/residents`);
    await expect(page.getByRole('heading', { name: 'Residents' })).toBeVisible();

    await accountMenu.click();
    await expect(page.getByRole('menuitem', { name: 'Whiteboards' })).toBeHidden();
    await page.keyboard.press('Escape');

    const fieldLink = page.locator('nav').getByRole('link', { name: 'Field', exact: true });
    await expect(fieldLink).toHaveAttribute('href', new RegExp(`/accounts/${switchedAccountId}/field$`));
    await fieldLink.click();
    await expect(page.getByRole('heading', { name: 'Field', exact: true })).toBeVisible();
    await expect(page.getByText('E2E Whiteboard').first()).toBeVisible();

    // After the switch, the account name in the header opens the new account's chats, and the logo goes home.
    const accountName = page.locator('nav').getByTestId('nav-account-name');
    await expect(accountName).toHaveText(`E2E ${setup.run_id} Team`);
    await accountName.click();
    await expect(page).toHaveURL(`/accounts/${switchedAccountId}/chats`);
    await page.locator('nav').getByTestId('nav-home-logo').click();
    await expect(page).toHaveURL(/\/$/);

    // On a computer, resting the mouse on the account name lists the other accounts; no click needed.
    await page.goto(`/accounts/${setup.empty_account_id}/chats`);
    const switcher = page.getByTestId('nav-account-switcher-panel');
    await expect(switcher).toBeHidden();
    await page.locator('nav').getByTestId('nav-account-name').hover();
    await expect(switcher).toBeVisible();
    await switcher.getByRole('link', { name: `E2E ${setup.run_id} Team` }).click();
    await expect(page).toHaveURL(`/accounts/${switchedAccountId}/chats`);
    await expect(page.locator('nav').getByTestId('nav-account-name')).toHaveText(`E2E ${setup.run_id} Team`);
  });

  test('user can commit a new resident without an inline promotion step', async ({ page }) => {
    await login(page, setup.primary_user, setup.password);
    await page.goto(`/accounts/${setup.account_id}/residents/new`);
    await page.getByRole('button', { name: 'Begin', exact: true }).click();
    await page.getByLabel('Display name', { exact: true }).fill('E2E New Resident');
    await page.getByRole('button', { name: 'Continue', exact: true }).click();
    await page.getByLabel('Initial soul seed', { exact: true }).fill('A synthetic beginning for the browser test.');
    await page.getByRole('button', { name: 'Continue', exact: true }).click();
    await page.getByRole('radio', { name: /I don't have my own keys/ }).click();
    await page.getByRole('button', { name: 'Continue', exact: true }).click();
    await page.getByRole('checkbox').check();
    await page.getByRole('button', { name: 'Create resident and commit this seed' }).click();
    await expect(page).toHaveURL(/\/residents\/[^/]+\/onboarding$/);
    await expect(page.getByRole('heading', { name: 'Preparing E2E New Resident' })).toBeVisible();
    await expect(page.getByRole('button', { name: /Promote/ })).toBeHidden();
  });

  test('chat messages sync between two logged-in browser windows', async ({ browser, page }) => {
    await login(page, setup.primary_user, setup.password);
    await startGroupChat(page, setup.account_id, 'Initial message from the primary user.');
    const chatUrl = page.url();

    const secondContext = await browser.newContext();
    const secondPage = await secondContext.newPage();
    await login(secondPage, setup.secondary_user, setup.password);
    await secondPage.goto(chatUrl);
    await expect(secondPage.getByText('Initial message from the primary user.')).toBeVisible();

    await secondPage.locator('main textarea').last().fill('Synced message from another browser.');
    await secondPage.getByRole('button', { name: 'Send message', exact: true }).click();

    await expect(page.getByText('Synced message from another browser.')).toBeVisible();
    await secondContext.close();
  });

  test('new conversations remain resident-backed without an account conversation-mode setting', async ({ page }) => {
    await login(page, setup.primary_user, setup.password);
    await page.goto(`/accounts/${setup.account_id}`);
    await expect(page.getByRole('heading', { name: 'General', exact: true })).toBeVisible();
    await expect(page.getByText('New Conversation Default')).toBeHidden();

    await page.goto(`/accounts/${setup.account_id}/chats`);
    const chatForm = page.locator('main');
    await expect(chatForm.getByRole('button', { name: /^Model$/i })).toBeHidden();
    await expect(page.getByLabel(/allow web access/i)).toBeHidden();
    await chatForm.getByRole('button', { name: 'Change' }).click();
    await expect(chatForm.getByRole('button', { name: /E2E Researcher/i })).toBeVisible();
    await expect(chatForm.getByRole('button', { name: /E2E Critic/i })).toBeVisible();
    await expect(chatForm.getByRole('button', { name: /E2E Paused Fork/i })).toBeVisible();
    await expect(chatForm.getByRole('button', { name: /E2E Inactive Fork/i })).toBeHidden();

    const agentButtonLabels = await chatForm.getByRole('button').filter({ hasText: /E2E/ }).allTextContents();
    expect(agentButtonLabels.findIndex((label) => label.includes('E2E Paused Fork'))).toBeGreaterThan(
      agentButtonLabels.findIndex((label) => label.includes('E2E Critic'))
    );
  });

  test('user can update profile details, timezone, and avatar', async ({ page, request }) => {
    await login(page, setup.primary_user, setup.password);
    await page.goto('/user/edit');
    await expect(page.getByRole('heading', { name: 'User Settings' })).toBeVisible();

    await page.getByLabel('First Name').fill('E2E Profile');
    await page.getByLabel('Last Name').fill('Tester');
    await page.getByText('Select your timezone').click();
    await page.getByRole('option', { name: /London/ }).click();
    await page.getByRole('button', { name: 'Save Changes' }).click();

    await expect(page.getByText(/Settings updated successfully/)).toBeVisible();

    // The picker sits inline in Settings: choosing a file saves it at once.
    await page.locator('[data-avatar-file]').setInputFiles('test/fixtures/files/test_avatar.png');
    await expect(page.locator('[data-avatar-dropzone] img')).toBeVisible();

    const stateResponse = await request.post('/test/e2e/state', {
      data: { run_id: setup.run_id, account_id: setup.account_id },
    });
    expect(stateResponse.ok()).toBe(true);
    const state = await stateResponse.json();
    expect(state.primary_user.full_name).toBe('E2E Profile Tester');
    expect(state.primary_user.timezone).toBe('London');
    expect(state.primary_user.avatar_attached).toBe(true);
  });

  test('owner can invite a user who accepts and joins the account', async ({ browser, page, request }) => {
    const invitedEmail = `e2e-${setup.run_id}-invitee@example.com`;

    await login(page, setup.primary_user, setup.password);
    await page.goto(`/accounts/${setup.account_id}`);
    await expect(page.getByRole('heading', { name: 'General', exact: true })).toBeVisible();

    await page
      .getByRole('navigation', { name: 'Account settings', exact: true })
      .getByRole('link', { name: 'Users', exact: true })
      .click();
    await expect(page).toHaveURL(/\/accounts\/[^/]+\/users$/);
    await expect(page.getByRole('heading', { name: 'Users', exact: true })).toBeVisible();

    await page.getByRole('button', { name: 'Invite Member' }).click();
    await page.getByLabel('Email Address').fill(invitedEmail);
    await page.getByRole('button', { name: 'Send Invitation' }).click();
    await expect(page).toHaveURL(/\/accounts\/[^/]+\/users$/);
    await expect(page.getByRole('cell', { name: invitedEmail })).toBeVisible();

    const invitationResponse = await request.post('/test/e2e/invitation_url', { data: { email: invitedEmail } });
    expect(invitationResponse.ok()).toBe(true);
    const { url } = await invitationResponse.json();

    const invitedContext = await browser.newContext();
    const invitedPage = await invitedContext.newPage();
    await invitedPage.goto(url);
    await expect(invitedPage.getByRole('heading', { name: 'Email Confirmed!' })).toBeVisible();
    await invitedPage.getByLabel('First Name').fill('Invited');
    await invitedPage.getByLabel('Last Name').fill('Member');
    await invitedPage.getByLabel('Password', { exact: true }).fill(setup.password);
    await invitedPage.getByLabel('Confirm Password').fill(setup.password);
    await invitedPage.getByRole('button', { name: 'Complete Setup' }).click();
    await expect(invitedPage).toHaveURL(setup.account_chats_path);
    await invitedContext.close();

    const state = await getRunState(request, setup.run_id);
    expect(state.account.members).toContainEqual(
      expect.objectContaining({
        email: invitedEmail,
        role: 'member',
        confirmed: true,
      })
    );
  });

  test('new flagship models are selectable with their reasoning controls', async ({ page }) => {
    await login(page, setup.primary_user, setup.password);
    await page.goto(setup.agents[0].edit_url);
    await page.getByRole('button', { name: 'Settings', exact: true }).click();
    const models = [
      ['GPT-6 Astra', 'Reasoning effort'],
      ['Gemini 3.8 Flash', 'Thinking level'],
      ['GPT-6 Astra Pro', 'Reasoning effort'],
      ['GPT-6 Sol', 'Reasoning effort'],
      ['GPT-6 Sol Pro', 'Reasoning effort'],
      ['GPT-6 Luna', 'Reasoning effort'],
      ['GPT-6 Luna Pro', 'Reasoning effort'],
      ['Claude Opus 5.5', 'Effort'],
      ['Claude Fable 5.1', 'Effort'],
      ['Grok 4.7', 'Reasoning effort'],
      ['MiMo V2.6 Pro', 'Thinking mode'],
      ['MiMo V2.6 Pro UltraSpeed', 'Thinking mode'],
      ['MiMo V2.6 Flash', 'Thinking mode'],
    ];
    let currentModel = 'openrouter/auto';
    for (const [label, control] of models) {
      await page.getByRole('button', { name: currentModel, exact: true }).click();
      await page.getByRole('option', { name: label, exact: true }).first().click();
      await expect(page.getByRole('button', { name: label, exact: true })).toBeVisible();
      await expect(page.getByTestId('model-effort').getByText(control, { exact: true })).toBeVisible();
      currentModel = label;
    }

    await page.getByRole('button', { name: currentModel, exact: true }).click();
    const filter = page.getByRole('combobox', { name: 'Find a model' });
    await expect(filter).toBeFocused();
    await filter.fill('no such model anywhere');
    await expect(page.getByTestId('model-filter-empty')).toBeVisible();
    await filter.fill('anthropic opus 5.5');
    await expect(page.getByRole('option').first()).toHaveText('Claude Opus 5.5');
    await expect(page.getByRole('option', { name: 'GPT-6 Astra', exact: true })).toHaveCount(0);
    await filter.press('Enter');
    await expect(page.getByRole('button', { name: 'Claude Opus 5.5', exact: true })).toBeVisible();
  });

  test('agent settings can be edited and saved', async ({ page, request }) => {
    await login(page, setup.primary_user, setup.password);
    await page.goto(setup.agents[0].edit_url);
    await expect(page.getByRole('heading', { name: 'Edit Resident' })).toBeVisible();

    await page.getByLabel('Display name').fill('E2E Refactor Sentinel');
    await page.getByRole('button', { name: 'Integrations' }).click();
    await expect(page.getByRole('heading', { name: 'Integrations' })).toBeVisible();
    await expect(page.getByRole('heading', { name: 'Telegram' })).toBeVisible();
    await page.getByRole('button', { name: 'Set up' }).click();
    await expect(page.getByRole('heading', { name: 'Create a Telegram bot' })).toBeVisible();
    await expect(page.getByRole('link', { name: '@BotFather in Telegram' })).toHaveAttribute(
      'href',
      'https://t.me/botfather'
    );
    await expect(page.getByText('/newbot')).toBeVisible();
    await page.getByRole('button', { name: 'All integrations' }).click();
    await expect(page.getByRole('button', { name: 'Set up' })).toBeVisible();

    await page.getByRole('button', { name: 'Settings' }).click();
    await expect(page.getByRole('heading', { name: 'Settings' })).toBeVisible();
    await page.getByLabel('Heartbeat wakes per day').fill('4');
    await page.getByRole('button', { name: 'Advanced settings', exact: true }).click();
    await page.locator('label[for="paused"]').click();
    await page.getByRole('button', { name: 'Update Resident' }).click();

    await expect(page).toHaveURL(/\/accounts\/[^/]+\/residents$/);
    await expect(page.getByText(/Resident updated/).first()).toBeVisible();

    const state = await getRunState(request, setup.run_id);
    expect(state.agents).toContainEqual(
      expect.objectContaining({
        name: 'E2E Refactor Sentinel',
        paused: true,
        heartbeat_wakes_per_day: 4,
      })
    );
  });

  test('account AI API keys can be configured without exposing saved values', async ({ page }) => {
    await login(page, setup.primary_user, setup.password);
    await page.goto(`/accounts/${setup.account_id}/agent_api_keys`);

    const openRouterKey = page.getByLabel('OpenRouter API key', { exact: true });
    await expect(openRouterKey).toHaveAttribute('type', 'password');
    await openRouterKey.fill('e2e-openrouter-secret');
    await expect(page.getByText('Shared AI keys are available as a fallback')).toBeHidden();

    await Promise.all([
      page.waitForResponse(
        (response) => response.url().endsWith('/agent_api_keys') && response.request().method() === 'PUT'
      ),
      page.getByRole('button', { name: 'Save model API keys' }).click(),
    ]);
    await expect(page.getByText('Set', { exact: true })).toBeVisible();
    await expect(page).toHaveURL(/\/accounts\/[^/]+\/agent_api_keys$/);

    await page.goto(`/accounts/${setup.account_id}/agent_api_keys`);
    await expect(page.getByText('Set', { exact: true })).toBeVisible();
    await expect(page.getByText('Not set', { exact: true })).toHaveCount(7);
    await expect(page.getByLabel('OpenRouter API key', { exact: true })).toHaveValue('');
    await expect(page.getByLabel('OpenRouter API key', { exact: true })).toHaveAttribute(
      'placeholder',
      'Enter a replacement key'
    );
    await expect(page.locator('body')).not.toContainText('e2e-openrouter-secret');
  });
});

test.describe('admin account management', () => {
  let setup;

  test.beforeEach(async ({ request }) => {
    setup = await setupRun(request);
  });

  test.afterEach(async ({ request }) => {
    await cleanupRun(request, setup.run_id);
  });

  test('site admin can add and remove members, convert account type, and disable an account', async ({
    page,
    request,
  }) => {
    page.on('dialog', (dialog) => dialog.accept());

    await login(page, setup.admin_user, setup.password);
    await page.goto(`/admin/accounts?account_id=${setup.account_id}`);
    const details = page.locator('main');
    await expect(details.getByRole('heading', { name: `E2E ${setup.run_id} Team` })).toBeVisible();

    const sharedAiCredentials = details.getByRole('switch', { name: 'Use shared keys as fallback' });
    await expect(sharedAiCredentials).toHaveAttribute('aria-checked', 'false');
    await sharedAiCredentials.click();
    await expect(sharedAiCredentials).toHaveAttribute('aria-checked', 'true');

    const secondaryRow = details.getByRole('row').filter({ hasText: setup.secondary_user.email });
    await expect(secondaryRow).toBeVisible();
    await secondaryRow.getByRole('button', { name: /remove/i }).click();
    await expect(secondaryRow).toBeHidden();

    await details.getByRole('button', { name: 'Convert to Personal' }).click();
    await expect(details.getByRole('button', { name: 'Convert to Team' })).toBeVisible();

    await details.getByRole('button', { name: 'Convert to Team' }).click();
    await expect(details.getByRole('button', { name: 'Convert to Personal' })).toBeVisible();

    await details.getByLabel('Existing user email').fill(setup.secondary_user.email);
    await details.getByRole('button', { name: 'Add User' }).click();
    const readdedSecondaryRow = details.getByRole('row').filter({ hasText: setup.secondary_user.email });
    await expect(readdedSecondaryRow).toBeVisible();

    await details.getByRole('button', { name: 'Disable Account' }).click();
    await expect(details.getByRole('button', { name: 'Enable Account' })).toBeVisible();

    const stateResponse = await request.post('/test/e2e/state', {
      data: { run_id: setup.run_id, account_id: setup.account_id },
    });
    expect(stateResponse.ok()).toBe(true);
    const state = await stateResponse.json();
    expect(state.account.members).toHaveLength(2);
    expect(state.account.members).toEqual(
      expect.arrayContaining([
        expect.objectContaining({ email: setup.primary_user.email, role: 'owner', confirmed: true }),
        expect.objectContaining({ email: setup.secondary_user.email, role: 'member', confirmed: true }),
      ])
    );
    expect(state.account.account_type).toBe('team');
    expect(state.account.disabled).toBe(true);
    expect(state.account.active).toBe(false);
    expect(state.account.use_system_ai_credentials).toBe(true);
  });
});
