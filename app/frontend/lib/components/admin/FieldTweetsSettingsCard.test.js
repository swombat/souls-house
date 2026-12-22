import { render, screen } from '@testing-library/svelte';
import { expect, test } from 'vitest';
import Card from './FieldTweetsSettingsCard.svelte';

test('the house-wide cap reads as money, however the server writes the decimal', () => {
  render(Card, { form: {}, status: { site_monthly_usd_cap: '60.0' } });
  expect(screen.getByText(/\(now \$60\)/)).toBeInTheDocument();
});
