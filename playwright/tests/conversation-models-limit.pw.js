import { test, expect } from '@playwright/experimental-ct-svelte';
import ConversationModelsHarness from '../ConversationModelsHarness.svelte';

const ids = (n) => Array.from({ length: n }, (_, i) => `anthropic/m${i + 1}`);

// #601: the server refuses more than its limit on save. The form shows the
// count and, at the limit, disables only the unticked boxes, so an owner can
// still swap one model for another before saving (Mira's acceptance test).
test('at the limit an owner can untick one and tick its replacement', async ({ mount, page }, testInfo) => {
  const component = await mount(ConversationModelsHarness, { props: { selected: ids(7) } });
  await component.getByRole('button', { name: /Additional available models/ }).click();
  const count = component.getByTestId('conversation-models-count');
  await expect(count).toHaveText('7 of 8 chosen.');
  await expect(component.getByRole('checkbox', { name: 'Model 9', exact: true })).toBeEnabled();

  await component.getByRole('checkbox', { name: 'Model 8', exact: true }).check();
  await expect(count).toContainText('8 of 8 chosen.');
  await expect(count).toContainText('untick one to choose another');
  await expect(component.getByRole('checkbox', { name: 'Model 9', exact: true })).toBeDisabled();
  await expect(component.getByRole('checkbox', { name: 'Model 10', exact: true })).toBeDisabled();
  await expect(component.getByRole('checkbox', { name: 'Model 1', exact: true })).toBeEnabled();
  await page.screenshot({ path: testInfo.outputPath('conversation-models-at-limit.png'), fullPage: true });

  await component.getByRole('checkbox', { name: 'Model 1', exact: true }).uncheck();
  await expect(count).toHaveText('7 of 8 chosen.');
  await component.getByRole('checkbox', { name: 'Model 9', exact: true }).check();
  await expect(count).toContainText('8 of 8 chosen.');
  const saved = (await component.getByTestId('saved-ids').textContent()).split(',');
  expect(saved).toHaveLength(8);
  expect(saved).toContain('anthropic/m9');
  expect(saved).not.toContain('anthropic/m1');
});

test('a stale listed model counts toward the limit, and removing it frees a slot', async ({ mount }) => {
  const component = await mount(ConversationModelsHarness, { props: { selected: [...ids(7), 'openai/old'] } });
  const count = component.getByTestId('conversation-models-count');
  await expect(count).toContainText('8 of 8 chosen.');
  await expect(component.getByRole('checkbox', { name: 'Model 8', exact: true })).toBeDisabled();
  await component.getByRole('button', { name: 'Remove' }).click();
  await expect(count).toHaveText('7 of 8 chosen.');
  await expect(component.getByRole('checkbox', { name: 'Model 8', exact: true })).toBeEnabled();
});
