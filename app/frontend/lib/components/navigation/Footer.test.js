import { render, screen } from '@testing-library/svelte';
import { afterEach, expect, test } from 'vitest';
import { enterPhoneApp, leavePhoneApp } from '../../../test/phone-app.js';
import Footer from './Footer.svelte';

afterEach(leavePhoneApp);

test('links to pricing on the web', () => {
  render(Footer);
  expect(screen.getByRole('link', { name: 'Pricing' })).toHaveAttribute('href', '/pricing');
});

test('has no pricing link inside the phone app', () => {
  enterPhoneApp();
  render(Footer);
  expect(screen.queryByRole('link', { name: 'Pricing' })).not.toBeInTheDocument();
  expect(screen.getByRole('link', { name: 'Features' })).toBeInTheDocument();
});
