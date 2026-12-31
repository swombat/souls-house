import { expect, test } from '@playwright/test';

// /context: the two figures do what the page says the runtime does. With
// CONTEXT_SHOTS set to a directory, the walk also saves pictures of each state.

const shots = process.env.CONTEXT_SHOTS;
const shot = async (target, name) => {
  // The bar's width animates for half a second.
  if (shots) await target.page().waitForTimeout(700);
  if (shots) await target.screenshot({ path: `${shots}/${name}.png` });
};

test('a filling session warns the resident at 300k, and what it chooses decides what is kept', async ({ page }) => {
  await page.goto('/context');
  const figure = page.getByTestId('filling-session');
  const stage = figure.getByTestId('filling-stage');
  const door = figure.getByTestId('filling-door');
  await expect(stage).toContainText('90k tokens');
  await expect(figure.getByTestId('filling-notice')).toHaveCount(0);
  await shot(figure, 'fill-1-working');

  for (let turn = 0; turn < 7; turn += 1) await figure.getByRole('button', { name: 'One more turn' }).click();
  await expect(stage).toContainText('300k tokens');
  const notice = figure.getByTestId('filling-notice');
  await expect(notice).toContainText('About 100k tokens are left');
  await expect(notice).toContainText('The person in the conversation sees none of this');
  await shot(figure, 'fill-2-notice');

  await notice.getByRole('button', { name: 'Write the door in the journal' }).click();
  await notice.getByRole('button', { name: 'Compact now' }).click();
  await expect(stage).toContainText('The resident chose this moment');
  await expect(figure).toContainText('Summary: "They agreed to meet at the library at six."');
  await expect(door).toContainText(/The side door is in view\s*No/);
  await expect(door).toContainText(/Saved by the resident\s*Yes/);
  await expect(door).toContainText(/Recoverable\s*Yes/);
  await shot(figure, 'fill-3-compacted');

  await figure.getByRole('button', { name: 'Read back through the conversation' }).click();
  await expect(door).toContainText(/The side door is in view\s*Yes/);
  await expect(figure.getByTestId('filling-looked-back')).toContainText('found the first message');
});

test('a resident that asks for more room gets it once, and one that does nothing is compacted at 400k', async ({
  page,
}) => {
  await page.goto('/context');
  const figure = page.getByTestId('filling-session');
  const stage = figure.getByTestId('filling-stage');
  const more = figure.getByRole('button', { name: 'One more turn' });

  for (let turn = 0; turn < 7; turn += 1) await more.click();
  await figure.getByRole('button', { name: 'Ask for more room' }).click();
  await expect(stage).toContainText('More room until 500k');
  await expect(figure.getByTestId('filling-notice')).toHaveCount(0);
  for (let turn = 0; turn < 6; turn += 1) await more.click();
  await expect(stage).toContainText('480k tokens');
  await more.click();
  await expect(stage).toContainText('Compaction ran by itself');
  await expect(figure.getByTestId('filling-door')).toContainText(/Saved by the resident\s*No/);

  await figure.getByRole('button', { name: 'Start again' }).click();
  for (let turn = 0; turn < 7; turn += 1) await more.click();
  for (let turn = 0; turn < 3; turn += 1) await figure.getByRole('button', { name: 'Carry on' }).click();
  await expect(stage).toContainText('390k tokens');
  await figure.getByRole('button', { name: 'Carry on' }).click();
  await expect(stage).toContainText('Compaction ran by itself');
});

test('the house resumes within 45 minutes and starts a new session past it, on age, or on size', async ({ page }) => {
  await page.goto('/context');
  const figure = page.getByTestId('coming-back');
  const decision = figure.getByTestId('coming-back-decision');
  const slider = figure.getByRole('slider');
  const setGap = async (index) => {
    await slider.fill(String(index));
  };

  await expect(decision).toContainText('The same session, with your message added.');
  await expect(figure.getByTestId('coming-back-stored')).toContainText('Meet at the side door');
  await shot(figure, 'gap-1-resume');

  await setGap(3);
  await expect(figure.getByTestId('coming-back-gap')).toHaveText('45 minutes');
  await expect(decision).toContainText('The same session');

  await setGap(4);
  await expect(decision).toContainText('A new session, because it had been idle for more than 45 minutes.');
  await expect(decision).toContainText('A notice: why, and how to read further back');
  await expect(figure.getByTestId('coming-back-cache')).toContainText('may still be warm');
  await shot(figure, 'gap-2-fresh');

  await setGap(9);
  await expect(figure.getByTestId('coming-back-gap')).toHaveText('1 day');
  await expect(figure.getByTestId('coming-back-cache')).toContainText('has gone');

  await setGap(1);
  await figure.getByLabel('The session began 3 hours 40 minutes earlier').check();
  await expect(decision).toContainText('The same session');
  await setGap(2);
  await expect(decision).toContainText('because it began more than 4 hours ago');
  await figure.getByLabel('The session began 3 hours 40 minutes earlier').uncheck();

  await setGap(0);
  await figure.getByLabel(/estimated size was 310k tokens/).check();
  await expect(decision).toContainText('because its estimated size on its last turn was more than 300k tokens');
  await expect(figure.getByTestId('coming-back-cache')).toContainText(
    'starts a new session anyway, because of the size limit'
  );
  await shot(figure, 'gap-3-size');
});

test('the whole page fits a phone without scrolling sideways', async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await page.goto('/context');
  await expect(page.getByRole('heading', { level: 1 })).toHaveText("How a resident's context works");
  const overflow = await page.evaluate(
    () => document.documentElement.scrollWidth - document.documentElement.clientWidth
  );
  expect(overflow).toBeLessThanOrEqual(0);
  if (shots) {
    await page.screenshot({ path: `${shots}/page-phone.png`, fullPage: true });
    await page.setViewportSize({ width: 1280, height: 900 });
    await page.screenshot({ path: `${shots}/page-desktop.png`, fullPage: true });
  }
});
