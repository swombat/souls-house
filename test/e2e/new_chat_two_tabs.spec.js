import { expect, test } from '@playwright/test';

test('each tab starts a conversation in its own room, not the one another tab opened last', async ({
  page,
  request,
}, testInfo) => {
  test.setTimeout(90_000);
  const response = await request.post('/test/e2e/setup', { data: { run_id: `two-tabs-${Date.now()}` } });
  expect(response.ok()).toBe(true);
  const setup = await response.json();
  const createRoom = async (name) => {
    const result = await request.post('/test/e2e/room_navigation_fixture', {
      data: { account_id: setup.account_id, operation: 'create', name },
    });
    expect(result.ok()).toBe(true);
    return result.json();
  };
  try {
    const work = await createRoom('Work');
    const chats = `/accounts/${setup.account_param}/chats`;
    await page.goto('/login');
    await page.getByLabel(/email/i).fill(setup.primary_user.email);
    await page.getByLabel(/password/i).fill(setup.password);
    await page.getByRole('button', { name: /log in/i }).click();
    await expect(page).not.toHaveURL(/\/login/);

    await page.goto(`${chats}?room=main`);
    const other = await page.context().newPage();
    await other.goto(`${chats}?room=${work.id}`);
    await expect(other.getByTestId('room-switcher')).toHaveText('Work');

    await page.getByRole('button', { name: 'New chat', exact: true }).click();
    await expect(page).toHaveURL(new RegExp(`${chats}/new\\?room=main$`));
    await expect(page.getByTestId('room-switcher')).toHaveText('Main');

    // A bare link opens in the last room chosen, and says so in its URL from then on.
    await other.reload();
    await expect(other.getByTestId('room-switcher')).toHaveText('Work');
    await page.goto(`${chats}/new`);
    await expect(page).toHaveURL(new RegExp(`${chats}/new\\?room=${work.id}$`));
    await other.goto(`${chats}?room=main`);
    await expect(other.getByTestId('room-switcher')).toHaveText('Main');

    // A live change makes the open page refresh itself; it stays in its room.
    const refreshed = page.waitForResponse((res) =>
      (res.request().headers()['x-inertia-partial-data'] || '').split(',').includes('current_room')
    );
    await createRoom('Later');
    expect((await (await refreshed).json()).props.current_room).toBe(work.id);
    await expect(page.getByTestId('room-switcher')).toHaveText('Work');

    await page.setViewportSize({ width: 390, height: 844 });
    await expect(page.getByTestId('new-chat-destination')).toHaveText(/New conversation in\s+Work/);
    await page.screenshot({ path: testInfo.outputPath('new-chat-destination-phone.png') });

    await page.getByTestId('message-composer').locator('textarea').fill('Synthetic two-tab test');
    await page.getByRole('button', { name: 'Start conversation' }).click();
    await expect(page).toHaveURL(/\/chats\/(?!new)[^/?]+$/);
    await page.setViewportSize({ width: 1280, height: 900 });
    await expect(page.getByTestId('room-switcher')).toHaveText('Work');
  } finally {
    await request.post('/test/e2e/cleanup', { data: { run_id: setup.run_id } });
  }
});
