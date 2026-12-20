import { fireEvent, render, screen } from '@testing-library/svelte';
import { page } from '@inertiajs/svelte';
import { router as coreRouter } from '@inertiajs/core';
import { tick } from 'svelte';
import { expect, test, vi } from 'vitest';
import ChatSidebarItem from './ChatSidebarItem.svelte';

// The unit-test Inertia mock swaps Link for a stub, which hides the bug this
// covers: the real Link's click visits the address it was mounted with, even
// after its href attribute has changed. So this file uses the real one.
vi.mock('@inertiajs/svelte', async (importOriginal) => {
  const original = await importOriginal();
  const { writable } = await import('svelte/store');
  const { default: Link } = await import('../../../../../node_modules/@inertiajs/svelte/dist/components/Link.svelte');
  return { ...original, Link, page: writable({ url: '/', props: {} }) };
});

// Pepe, Panda, 18 Dec: Hidden switched off, then a click on a conversation
// opened it with show_hidden=true and every hidden one came back.
test('a click on a conversation follows the filter as it is now, not as it was when the row appeared', async () => {
  const visit = vi.spyOn(coreRouter, 'visit').mockImplementation(() => {});
  page.set({ url: '/accounts/house/chats', props: {} });
  const chat = { id: 'one', title: 'One' };
  const { rerender } = render(ChatSidebarItem, { chat, accountId: 'house', filterParams: { show_hidden: true } });

  await rerender({ chat, accountId: 'house', filterParams: {} });
  await tick();
  const link = screen.getByRole('link', { name: /One/ });
  expect(new URL(link.href).searchParams.get('show_hidden')).toBeNull();

  await fireEvent.click(link);
  const target = new URL(visit.mock.calls.at(-1)[0], window.location.origin);
  expect(target.pathname).toBe('/accounts/house/chats/one');
  expect(target.searchParams.get('show_hidden')).toBeNull();
});
