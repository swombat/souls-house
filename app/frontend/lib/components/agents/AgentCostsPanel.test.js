import { render, screen } from '@testing-library/svelte';
import { expect, test } from 'vitest';
import Panel from './AgentCostsPanel.svelte';

const unestimated = [
  { agent_name: 'Wing', model: 'future-model', interaction_count: 2, reason: 'no price is configured for this model' },
];

test('shows unpriced usage even when there are no estimates', () => {
  render(Panel, { report: { unestimated } });
  expect(screen.getByRole('region', { name: 'Unestimated usage' })).toBeVisible();
  expect(screen.getByText(/unavailable does not mean free/)).toBeVisible();
  expect(screen.getByText(/future-model/)).toHaveTextContent('2 interactions');
  expect(screen.getByText(/No estimated interaction costs/)).toBeVisible();
  expect(screen.queryByText('≈$0.0000')).not.toBeInTheDocument();
});

test('shows partial totals alongside excluded usage', () => {
  render(Panel, { report: { unestimated, total_amount_usd: '1.25', interaction_count: 1, days: [] } });
  expect(screen.getByText('≈$1.25')).toBeVisible();
  expect(screen.getByRole('region', { name: 'Unestimated usage' })).toBeVisible();
});

test('does not warn when all recorded usage is priced', () => {
  render(Panel, { report: { unestimated: [], total_amount_usd: '1.25', interaction_count: 1, days: [] } });
  expect(screen.queryByRole('region', { name: 'Unestimated usage' })).not.toBeInTheDocument();
});

const wakeSources = {
  window_days: 7,
  rows: [
    { key: 'person', runs: 3, unpriced_runs: 0, amount_usd: '0.30', subscription_estimate_usd: null },
    { key: 'own_schedule', runs: 5, unpriced_runs: 1, amount_usd: '0.0', subscription_estimate_usd: '1.20' },
    { key: 'unknown', runs: 0, unpriced_runs: 0, amount_usd: '0.0', subscription_estimate_usd: null },
  ],
  total: { runs: 8, unpriced_runs: 1, amount_usd: '0.30', subscription_estimate_usd: '1.20' },
};

test('shows what woke the resident, with subscription runs as an API-equivalent', () => {
  render(Panel, { report: { unestimated: [], wake_sources: wakeSources } });
  const table = screen.getByRole('region', { name: 'What woke it' });
  expect(table).toHaveTextContent('Every run in the last 7 days');
  const own = table.querySelector('[data-wake-source="own_schedule"]');
  expect(own).toHaveTextContent('Its own schedule');
  expect(own).toHaveTextContent('5');
  expect(own).toHaveTextContent('≈$1.20 API-equivalent (subscription)');
  expect(own).toHaveTextContent('1 run without a price');
  expect(table.querySelector('[data-wake-source="unknown"]')).toHaveTextContent('Unknown');
  expect(table.querySelector('[data-wake-source="total"]')).toHaveTextContent('8');
});

test('leaves the table out when the report has none', () => {
  render(Panel, { report: { unestimated: [] } });
  expect(screen.queryByRole('region', { name: 'What woke it' })).not.toBeInTheDocument();
});
