import { expect, test } from '@playwright/test';

// Pepe (eLmbMj): name a speaker from the Field list, "one less click". The
// amber badge goes to the recording's Speakers; a one-speaker recording opens
// its picker there, once.
test('the "to name" badge goes to Speakers, opening the picker on a solo recording', async ({ page, request }) => {
  test.setTimeout(90_000);
  const setup = await (await request.post('/test/e2e/setup', { data: { run_id: `name-list-${Date.now()}` } })).json();
  const fixture = (data) =>
    request
      .post('/test/e2e/field_recording_fixture', {
        data: { account_id: setup.account_id, speakers_ready: true, ...data },
      })
      .then((response) => response.json());
  const solo = await fixture({ title: 'Solo journal', solo: true });
  const pair = await fixture({ title: 'Two people talking' });

  await page.goto('/login');
  await page.getByLabel(/email/i).fill(setup.primary_user.email);
  await page.getByLabel(/password/i).fill(setup.password);
  await page.getByRole('button', { name: /log in/i }).click();
  await expect(page).not.toHaveURL(/\/login/);
  const base = `/accounts/${setup.account_param}/field`;

  // Solo: the badge opens the recording with the picker ready.
  await page.goto(`${base}?tab=recordings`);
  const soloItem = page.getByTestId('field-item').filter({ hasText: 'Solo journal' });
  await soloItem.getByTestId('field-unnamed-speakers').click();
  await expect(page).toHaveURL(new RegExp(`/recordings/${solo.recording_param}#speakers$`));
  const picker = page.getByPlaceholder('Their name');
  await expect(picker).toBeVisible();
  // Closed to listen first, it stays closed.
  await page.keyboard.press('Escape');
  await expect(picker).toBeHidden();
  await page.reload();
  await expect(page.getByTestId('speaker-card')).toHaveCount(1);
  await expect(picker).toBeHidden();

  // Two speakers: no picker; the first "Who's this?" has focus.
  await page.goto(`${base}?tab=recordings`);
  const pairItem = page.getByTestId('field-item').filter({ hasText: 'Two people talking' });
  await pairItem.getByTestId('field-unnamed-speakers').click();
  await expect(page).toHaveURL(new RegExp(`/recordings/${pair.recording_param}#speakers$`));
  await expect(page.getByTestId('speaker-chip').first()).toBeFocused();
  await expect(picker).toBeHidden();

  // The rest of the item still selects it in the list, as before.
  await page.goto(`${base}?tab=recordings`);
  await page.getByTestId('field-item').filter({ hasText: 'Two people talking' }).click();
  await expect(page).toHaveURL(/item=recording-/);
  await expect(page.getByTestId('field-recording-viewer')).toBeVisible();
});

// Mira, #1376: on a phone the grid is one column, so the first unnamed
// speaker can sit below several named ones. It has to be in view, not only
// focused.
test('on a phone, the first unnamed speaker below named ones is brought into view', async ({ page, request }) => {
  test.setTimeout(90_000);
  await page.setViewportSize({ width: 390, height: 600 });
  const setup = await (await request.post('/test/e2e/setup', { data: { run_id: `name-phone-${Date.now()}` } })).json();
  const crowd = await (
    await request.post('/test/e2e/field_recording_fixture', {
      data: { account_id: setup.account_id, speakers_ready: true, title: 'Mostly named', speakers: 6, named: 5 },
    })
  ).json();

  await page.goto('/login');
  await page.getByLabel(/email/i).fill(setup.primary_user.email);
  await page.getByLabel(/password/i).fill(setup.password);
  await page.getByRole('button', { name: /log in/i }).click();
  await expect(page).not.toHaveURL(/\/login/);

  await page.goto(`/accounts/${setup.account_param}/field?tab=recordings`);
  await page
    .getByTestId('field-item')
    .filter({ hasText: 'Mostly named' })
    .getByTestId('field-unnamed-speakers')
    .click();
  await expect(page).toHaveURL(new RegExp(`/recordings/${crowd.recording_param}#speakers$`));
  await expect(page.getByTestId('speaker-card')).toHaveCount(6);
  const chip = page.getByTestId('speaker-card').last().getByTestId('speaker-chip');
  await expect(chip).toHaveText("Who's this?");
  await expect(chip).toBeFocused();
  await expect(chip).toBeInViewport();
  await expect(page.getByPlaceholder('Their name')).toBeHidden();
});
