import { render, screen, fireEvent, waitFor } from '@testing-library/svelte';
import { vi } from 'vitest';
import AgentPaidConversationModels from './AgentPaidConversationModels.svelte';

const KIMI = 'moonshotai/kimi-k3.1-pro';

function policy(overrides = {}) {
  return {
    available: true,
    imported_home: false,
    paid_selection_enabled: true,
    paid_selection_version: 'v1',
    paid_selection_problem: null,
    paid_model_choices: [{ model_id: KIMI, label: 'Kimi K3.1 Pro', rate: '$2 in / $10 out per M tokens', selected: true }],
    ...overrides,
  };
}

function respond(status, json) {
  return Promise.resolve({ ok: status < 400, status, json: () => Promise.resolve(json) });
}

afterEach(() => vi.unstubAllGlobals());

test('a list-only change sends only the list, with the version the page loaded, never the switch', async () => {
  const fetch = vi.fn().mockReturnValueOnce(respond(200, policy())).mockReturnValueOnce(respond(200, policy()));
  vi.stubGlobal('fetch', fetch);
  render(AgentPaidConversationModels, { url: '/policy' });
  await fireEvent.click(await screen.findByRole('checkbox'));
  await fireEvent.click(screen.getByTestId('paid-models-save'));

  await waitFor(() => expect(fetch).toHaveBeenCalledTimes(2));
  const body = JSON.parse(fetch.mock.calls[1][1].body).fallback_policy;
  expect(body).toEqual({ paid_model_ids: [], paid_selection_version: 'v1' });
});

test('a save refused as stale shows why and reloads what is current', async () => {
  const fetch = vi
    .fn()
    .mockReturnValueOnce(respond(200, policy()))
    .mockReturnValueOnce(respond(409, { error: 'These paid model settings were changed elsewhere.' }))
    .mockReturnValueOnce(respond(200, policy({ paid_selection_enabled: false, paid_selection_version: 'v2' })));
  vi.stubGlobal('fetch', fetch);
  render(AgentPaidConversationModels, { url: '/policy' });
  await fireEvent.click(await screen.findByRole('checkbox'));
  await fireEvent.click(screen.getByTestId('paid-models-save'));

  expect(await screen.findByText(/changed elsewhere/)).toBeInTheDocument();
  await waitFor(() => expect(fetch).toHaveBeenCalledTimes(3));
  await waitFor(() => expect(screen.getByTestId('paid-models-enabled')).toHaveAttribute('aria-checked', 'false'));
});
