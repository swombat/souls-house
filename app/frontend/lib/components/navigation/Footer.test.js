import { render, screen } from '@testing-library/svelte';
import { page } from '@inertiajs/svelte';
import { afterEach, expect, test, vi } from 'vitest';
import { enterPhoneApp, leavePhoneApp } from '../../../test/phone-app.js';
import Footer from './Footer.svelte';

vi.mock('@inertiajs/svelte', async (importOriginal) => {
  const original = await importOriginal();
  const { writable } = await import('svelte/store');
  return { ...original, page: writable({ props: {} }) };
});

const ios = 'https://apps.apple.com/app/souls-house/id6844099599';
const android = 'https://play.google.com/store/apps/details?id=house.souls.app';

afterEach(() => {
  leavePhoneApp();
  page.set({ props: {} });
});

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

test('links to no phone app until Site Admin holds its store link', () => {
  page.set({ props: { site_settings: { ios_app_url: null, android_app_url: null } } });
  render(Footer);
  expect(screen.queryByRole('link', { name: 'iPhone app' })).not.toBeInTheDocument();
  expect(screen.queryByRole('link', { name: 'Android app' })).not.toBeInTheDocument();
  expect(screen.queryByText('(in supported countries)')).not.toBeInTheDocument();
});

test('links to each phone app that is out', () => {
  page.set({ props: { site_settings: { ios_app_url: ios, android_app_url: null } } });
  render(Footer);
  expect(screen.getByRole('link', { name: 'iPhone app' })).toHaveAttribute('href', ios);
  expect(screen.getByText('(in supported countries)')).toBeInTheDocument();
  expect(screen.queryByRole('link', { name: 'Android app' })).not.toBeInTheDocument();
});

test('has no store links inside the phone app', () => {
  enterPhoneApp();
  page.set({ props: { site_settings: { ios_app_url: ios, android_app_url: android } } });
  render(Footer);
  expect(screen.queryByRole('link', { name: 'iPhone app' })).not.toBeInTheDocument();
  expect(screen.queryByRole('link', { name: 'Android app' })).not.toBeInTheDocument();
});
