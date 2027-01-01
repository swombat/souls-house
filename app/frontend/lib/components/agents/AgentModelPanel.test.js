import { fireEvent, render, screen } from '@testing-library/svelte';
import { get, writable } from 'svelte/store';
import { expect, test } from 'vitest';
import AgentModelPanel from './AgentModelPanel.svelte';

Element.prototype.scrollIntoView ??= () => {};

const reasoning = {
  label: 'Reasoning effort',
  default: 'medium',
  options: [
    { value: 'low', label: 'Low' },
    { value: 'medium', label: 'Medium' },
    { value: 'max', label: 'Max' },
  ],
};
const groupedModels = {
  Anthropic: [
    { model_id: 'opus', label: 'Claude Opus 5.5', reasoning },
    { model_id: 'fable', label: 'Claude Fable 5.1', reasoning },
  ],
};

// Mira, #1579: Opus low stayed put when Fable, at max as an alternative, was
// made the default, because low is a valid effort on Fable too.
test('a model made the default brings its own effort, and going back restores the other', async () => {
  const form = writable({ agent: { reasoning_effort: 'low', model_efforts: { fable: 'max' } }, errors: {} });
  render(AgentModelPanel, { form, groupedModels, selectedModel: 'opus' });
  const choose = async (from, to) => {
    await fireEvent.click(screen.getByRole('button', { name: from }));
    await fireEvent.click(await screen.findByRole('option', { name: to }));
  };
  await choose('Claude Opus 5.5', 'Claude Fable 5.1');
  expect(get(form).agent.reasoning_effort).toBe('max');
  await choose('Claude Fable 5.1', 'Claude Opus 5.5');
  expect(get(form).agent.reasoning_effort).toBe('low');
});
