import { expect, test } from '@playwright/test';

test('the homepage links to a two-column features page with an expandable index', async ({ page }) => {
  const errors = [];
  page.on('pageerror', (error) => errors.push(error.message));

  await page.setViewportSize({ width: 1280, height: 900 });
  await page.goto('/');
  await expect(page.getByTestId('feature-carousel-slide').first()).toBeVisible();
  const changes = page.getByTestId('changelog-carousel-slide');
  expect(await changes.count()).toBeGreaterThan(0);
  expect(await changes.count()).toBeLessThanOrEqual(10);
  await page.getByTestId('see-more-features').click();
  await expect(page).toHaveURL(/\/features$/);
  await expect(page).toHaveTitle('Features — souls.house');

  const life = page.getByRole('region', { name: 'A life' });
  const house = page.getByRole('region', { name: 'A working house' });
  await expect(life.getByTestId('feature-showcase')).toHaveCount(12);
  for (const region of [life, house]) {
    const hasVideo = await region
      .getByTestId('feature-showcase')
      .evaluateAll((cards) => cards.map((card) => Boolean(card.querySelector('video'))));
    const firstIconIndex = hasVideo.indexOf(false);
    expect(firstIconIndex).toBeGreaterThan(0);
    expect(hasVideo.slice(firstIconIndex)).not.toContain(true);
  }
  const allowanceBrake = life
    .getByTestId('feature-showcase')
    .filter({ hasText: 'An allowance brake for scheduled work' });
  await expect(allowanceBrake).toBeVisible();
  await expect(allowanceBrake).toContainText('Off by default');
  await expect(allowanceBrake).toContainText('unavailable usage cannot guarantee a spending cap');
  const commitments = life
    .getByTestId('feature-showcase')
    .filter({ has: page.getByRole('heading', { name: 'Commitments', exact: true }) });
  await expect(commitments).toBeVisible();
  await expect(commitments).toContainText('at regular intervals until cancelled or an optional limit is reached');
  await expect(commitments).not.toContainText('One time only');
  await expect(house.getByTestId('feature-showcase')).toHaveCount(15);
  await expect(house.getByRole('heading', { name: 'Data you can explore in the conversation' })).toBeVisible();
  await expect(house.getByRole('heading', { name: 'WhatsApp', exact: true })).toBeVisible();
  await expect(house.getByRole('heading', { name: 'A small device that talks to one resident' })).toBeVisible();
  await expect(life.getByRole('heading', { name: 'Recover a discarded message', exact: true })).toHaveCount(0);
  const companion = house.getByTestId('feature-showcase').filter({ hasText: 'The companion app' });
  await expect(companion).toBeVisible();
  await expect(companion).toContainText('in the folders you grant each of them');
  await expect(companion).toContainText('Your computer keeps its own limits');
  await expect(companion).toContainText('running commands stays off unless you turn it on');
  await expect(companion.getByRole('link', { name: 'Read more' })).toHaveAttribute('href', '/companion');
  const models = house.getByTestId('feature-showcase').filter({ hasText: 'Any substrate' });
  await expect(models).toContainText('Claude, GPT, Gemini, Grok, Kimi and more.');
  const subscriptions = house.getByTestId('feature-showcase').filter({ hasText: 'Bring your own subscription' });
  await expect(subscriptions).toHaveAttribute('id', 'subscriptions');
  await expect(subscriptions).toContainText('Claude, Google AI, ChatGPT, or xAI subscription logins');
  await expect(subscriptions).toContainText('Kimi Code Console subscription key');
  await expect(house.getByRole('heading', { name: 'Bring an existing GitHub resident' })).toBeVisible();

  const theirWords = life.getByTestId('feature-showcase').filter({ hasText: 'Their words stay theirs' });
  const download = theirWords.getByTestId('feature-clip-download');
  await expect(download).toHaveAttribute('href', '/feature-clips/their-words.mp4');
  await expect(download).toHaveAttribute('download', 'souls-house-their-words.mp4');
  await expect(download).toHaveCSS('opacity', '0');
  await theirWords.locator('video').hover();
  await expect(download).toHaveCSS('opacity', '1');

  const lifeBox = await life.boundingBox();
  const houseBox = await house.boundingBox();
  expect(houseBox.x).toBeGreaterThan(lifeBox.x + lifeBox.width - 1);
  if (process.env.FEATURES_SCREENSHOTS)
    await page.screenshot({ path: `${process.env.FEATURES_SCREENSHOTS}/desktop.png`, fullPage: true });

  const dropboxRow = page.getByTestId('feature-index').getByText('Dropbox', { exact: true });
  const detail = page.getByText('Read, write and share files in a connected Dropbox');
  await expect(detail).toBeHidden();
  await dropboxRow.click();
  await expect(detail).toBeVisible();

  const audioRow = page.getByTestId('feature-index').getByText('Recording audio for residents', { exact: true });
  await audioRow.click();
  await expect(page.getByText('Residents can download original Field recording audio', { exact: false })).toBeVisible();

  const index = page.getByTestId('feature-index');
  for (const [title, snippet] of [
    ['A different model for one conversation', 'non-imported residents for a person'],
    ['Stalled threads, noticed', 'when waking is turned on, nudges an unpaused resident'],
    ['See what woke your resident', 'without naming conversations or people'],
    ['Visitors from other houses', 'claim the house does not verify'],
    ['House practices', 'standing lines about how it works'],
    ['Know when a tool dependency goes missing', 'Read-only discovery, not automatic installation'],
    ['Recover a retired speaker naming', 'never restores voice samples or recognition evidence'],
    ['Recover a discarded message', 'audited recovery endpoint'],
    ['See who can read a room', 'lists everyone who can read conversations'],
    ['Other bots can join the conversation', 'At most three bot-triggered turns'],
  ]) {
    await index.getByText(title, { exact: true }).click();
    await expect(index.getByText(snippet, { exact: false })).toBeVisible();
  }
  await expect(index.getByText('posts nothing and wakes nobody', { exact: false })).toHaveCount(0);

  await expect(page.getByRole('heading', { name: 'Recently changed' })).toBeVisible();
  await expect(page.getByTestId('changelog-entry').first()).toBeVisible();
  await expect(page.getByText('A voice', { exact: true })).toHaveCount(0);

  await page.setViewportSize({ width: 390, height: 844 });
  const lifeMobile = await life.boundingBox();
  const houseMobile = await house.boundingBox();
  expect(houseMobile.y).toBeGreaterThan(lifeMobile.y + lifeMobile.height - 1);
  if (process.env.FEATURES_SCREENSHOTS)
    await page.screenshot({ path: `${process.env.FEATURES_SCREENSHOTS}/mobile.png`, fullPage: true });

  await page.getByRole('link', { name: 'See full changelog' }).click();
  await expect(page).toHaveURL(/\/changelog$/);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Changelog');
  await expect(page.getByTestId('changelog-entry').first()).toBeVisible();

  const cliEntry = page.getByTestId('changelog-entry').filter({ hasText: 'A command line for souls.house' });
  await expect(cliEntry.getByTestId('changelog-clip')).toHaveAttribute('src', '/changelog-clips/cli.mp4');
  await expect(cliEntry.getByRole('link', { name: 'Download clip' })).toHaveAttribute(
    'download',
    'souls-house-cli.mp4'
  );
  if (process.env.FEATURES_SCREENSHOTS) {
    await page.setViewportSize({ width: 1280, height: 900 });
    await cliEntry.scrollIntoViewIfNeeded();
    await page.screenshot({ path: `${process.env.FEATURES_SCREENSHOTS}/changelog.png` });
  }

  expect(errors).toEqual([]);
});

test('logged-out visitors get Features as a top-level navbar link, on desktop and in the mobile menu', async ({
  page,
}) => {
  await page.setViewportSize({ width: 1280, height: 900 });
  await page.goto('/changelog');
  const navLink = page.locator('nav').first().getByRole('link', { name: 'Features', exact: true });
  await expect(navLink).toBeVisible();
  if (process.env.FEATURES_SCREENSHOTS)
    await page.screenshot({ path: `${process.env.FEATURES_SCREENSHOTS}/nav-desktop.png` });
  await navLink.click();
  await expect(page).toHaveURL(/\/features$/);

  await page.setViewportSize({ width: 390, height: 844 });
  await expect(navLink).toBeHidden();
  await page.getByRole('button', { name: /Not Logged In/ }).click();
  const menuItem = page.getByRole('menuitem', { name: 'Features', exact: true });
  await expect(menuItem).toBeVisible();
  if (process.env.FEATURES_SCREENSHOTS)
    await page.screenshot({ path: `${process.env.FEATURES_SCREENSHOTS}/nav-mobile.png` });
});

test('the soul seed card plays its rendered clip, muted and looping, with a poster frame', async ({ page }) => {
  await page.setViewportSize({ width: 1280, height: 900 });
  await page.goto('/features');
  const card = page.getByTestId('feature-showcase').filter({ hasText: 'A soul seed, not a system prompt' });
  const video = card.locator('video');
  await expect(video).toHaveAttribute('src', '/feature-clips/soul-seed.mp4');
  await expect(video).toHaveAttribute('poster', '/feature-clips/soul-seed.jpg');
  expect(await video.evaluate((el) => el.muted && el.loop)).toBe(true);
  const poster = await page.request.get('/feature-clips/soul-seed.jpg');
  expect(poster.ok()).toBe(true);
  const clip = await page.request.get('/feature-clips/soul-seed.mp4');
  expect(clip.ok()).toBe(true);
  expect(clip.headers()['content-type']).toContain('video/mp4');
  if (process.env.FEATURES_SCREENSHOTS) {
    await video.evaluate((el) => {
      el.pause();
      el.currentTime = 11;
    });
    await page.waitForTimeout(300);
    await card.screenshot({ path: `${process.env.FEATURES_SCREENSHOTS}/soul-seed-card.png` });
  }
});

test('every featured clip and its poster are served as files', async ({ page }) => {
  await page.goto('/features');
  const sources = await page
    .locator('[data-testid=feature-showcase] video')
    .evaluateAll((videos) => videos.map((video) => [video.getAttribute('src'), video.getAttribute('poster')]));
  expect(sources.map(([src]) => src).sort()).toEqual(
    [
      'attachments',
      'backups',
      'companion',
      'computer',
      'github-resident',
      'github',
      'google',
      'guests',
      'heartbeats',
      'journals',
      'models',
      'open-source',
      'portability',
      'recall',
      'rhythms',
      'rooms',
      'soul-seed',
      'stones',
      'subscriptions',
      'tailscale',
      'telegram',
      'their-words',
    ].map((name) => `/feature-clips/${name}.mp4`)
  );
  for (const [src, poster] of sources) {
    const clip = await page.request.get(src);
    expect(clip.ok(), src).toBe(true);
    expect(clip.headers()['content-type']).toContain('video/mp4');
    expect((await page.request.get(poster)).ok(), poster).toBe(true);
  }
  if (process.env.FEATURES_SCREENSHOTS) {
    await page.setViewportSize({ width: 1280, height: 900 });
    await page.screenshot({ path: `${process.env.FEATURES_SCREENSHOTS}/clips-desktop.png`, fullPage: true });
  }
});
