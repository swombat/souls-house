import { render, screen } from '@testing-library/svelte';
import { enterPhoneApp, leavePhoneApp } from '../../../test/phone-app.js';
import AsleepBanner from './AsleepBanner.svelte';

afterEach(leavePhoneApp);

test('says the resident is asleep, that nothing is lost, and offers the way to wake them', () => {
  render(AsleepBanner, { name: 'Aria', billingUrl: '/accounts/a/billing' });
  const banner = screen.getByTestId('asleep-banner');
  expect(banner).toHaveTextContent('Aria is asleep');
  expect(banner).toHaveTextContent('untouched');
  expect(screen.getByRole('link', { name: 'Pay to wake Aria' })).toHaveAttribute('href', '/accounts/a/billing');
});

test('someone who cannot pay sees the state but no pay button', () => {
  render(AsleepBanner, { name: 'Aria', billingUrl: null });
  expect(screen.getByTestId('asleep-banner')).toHaveTextContent('Aria is asleep');
  expect(screen.queryByRole('link')).not.toBeInTheDocument();
});

test('inside the phone app it says where plans are managed, with no pay button', () => {
  enterPhoneApp();
  render(AsleepBanner, { name: 'Aria', billingUrl: '/accounts/a/billing' });
  const banner = screen.getByTestId('asleep-banner');
  expect(banner).toHaveTextContent('Plans are managed on the web at souls.house.');
  expect(banner).not.toHaveTextContent('Paying wakes them');
  expect(screen.queryByRole('link')).not.toBeInTheDocument();
});
