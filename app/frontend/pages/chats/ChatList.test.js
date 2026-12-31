import { fireEvent, render, screen } from '@testing-library/svelte';
import { page, router } from '@inertiajs/svelte';
import { tick } from 'svelte';
import { beforeEach, expect, test, vi } from 'vitest';
import ChatList from './ChatList.svelte';

vi.mock('@inertiajs/svelte', async (importOriginal) => {
  const original = await importOriginal();
  const { writable } = await import('svelte/store');
  return { ...original, page: writable({ url: '/', props: {} }) };
});
vi.mock('$lib/use-sync', () => ({ createDynamicSync: () => () => {} }));

function visit(url, props = {}) {
  window.history.replaceState({}, '', url);
  page.set({ url, props });
}

beforeEach(() => visit('/accounts/house/chats'));

async function openFilter() {
  await fireEvent.click(screen.getByTestId('chat-filter-trigger'));
  await tick();
}

test('ordinary users get an unchecked Archived checkbox without the deleted control', async () => {
  render(ChatList, { accountId: 'house' });
  await openFilter();
  expect(screen.getByRole('checkbox', { name: 'Archived' })).not.toBeChecked();
  expect(screen.queryByRole('checkbox', { name: 'Deleted' })).not.toBeInTheDocument();
});

test('Archived adds and removes only its own URL parameter', async () => {
  visit('/accounts/house/chats?room=all&show_deleted=true', { is_account_admin: true });
  render(ChatList, { accountId: 'house' });
  await openFilter();

  await fireEvent.click(screen.getByRole('checkbox', { name: 'Archived' }));
  let target = new URL(router.visit.mock.calls.at(-1)[0]);
  expect(target.pathname).toBe('/accounts/house/chats');
  expect(Object.fromEntries(target.searchParams)).toEqual({
    room: 'all',
    show_deleted: 'true',
    show_archived: 'true',
  });
  expect(router.visit).toHaveBeenLastCalledWith(target.toString(), { preserveState: true });

  visit(target.pathname + target.search, { is_account_admin: true });
  await tick();
  expect(screen.getByRole('checkbox', { name: 'Archived' })).toBeChecked();
  await fireEvent.click(screen.getByRole('checkbox', { name: 'Archived' }));
  target = new URL(router.visit.mock.calls.at(-1)[0]);
  expect(Object.fromEntries(target.searchParams)).toEqual({ room: 'all', show_deleted: 'true' });
});

test('checkbox follows navigation and history URLs while the sidebar stays mounted', async () => {
  visit('/accounts/house/chats?show_archived=true');
  render(ChatList, { accountId: 'house' });
  await openFilter();
  expect(screen.getByRole('checkbox', { name: 'Archived' })).toBeChecked();

  visit('/accounts/house/chats?show_archived=false');
  await tick();
  expect(screen.getByRole('checkbox', { name: 'Archived' })).not.toBeChecked();

  visit('/accounts/house/chats?show_archived=true');
  await tick();
  expect(screen.getByRole('checkbox', { name: 'Archived' })).toBeChecked();
});

test.each([undefined, 'all'])(
  'conversation links carry the archived filter with current room %s',
  async (currentRoom) => {
    visit('/accounts/house/chats?show_archived=true', { current_room: currentRoom });
    render(ChatList, { accountId: 'house', chats: [{ id: 'old', title: 'Old conversation', archived: true }] });
    let target = new URL(screen.getByRole('link', { name: /Old conversation/ }).href);
    expect(target.pathname).toBe('/accounts/house/chats/old');
    expect(target.searchParams.get('show_archived')).toBe('true');
    expect(target.searchParams.get('room')).toBe(currentRoom || null);

    visit('/accounts/house/chats', { current_room: currentRoom });
    await tick();
    target = new URL(screen.getByRole('link', { name: /Old conversation/ }).href);
    expect(target.searchParams.has('show_archived')).toBe(false);
    expect(target.searchParams.get('room')).toBe(currentRoom || null);
  }
);

test.each([{ is_account_admin: true }, { user: { site_admin: true } }])(
  'existing deleted permissions and toggle preserve the archived filter: %j',
  async (props) => {
    visit('/accounts/house/chats?room=all&show_archived=true', props);
    render(ChatList, { accountId: 'house' });
    await openFilter();
    expect(screen.getByRole('checkbox', { name: 'Archived' })).toBeChecked();
    expect(screen.getByRole('checkbox', { name: 'Deleted' })).not.toBeChecked();

    await fireEvent.click(screen.getByRole('checkbox', { name: 'Deleted' }));
    const target = new URL(router.visit.mock.calls.at(-1)[0]);
    expect(Object.fromEntries(target.searchParams)).toEqual({
      room: 'all',
      show_archived: 'true',
      show_deleted: 'true',
    });
  }
);

test('Hidden and a tag each set only their own URL parameter, and links carry them', async () => {
  const visualTags = [
    { id: 'done', label: 'Done', icon: 'Checks', colour: 'green', hides_from_list: true },
    { id: 'work', label: 'Work', icon: 'Wrench', colour: 'blue' },
  ];
  visit('/accounts/house/chats?room=all', { visual_tags: visualTags });
  render(ChatList, { accountId: 'house', chats: [{ id: 'c1', title: 'One' }] });
  await openFilter();
  expect(screen.getByRole('checkbox', { name: 'Hidden' })).not.toBeChecked();

  await fireEvent.click(screen.getByRole('checkbox', { name: 'Hidden' }));
  let target = new URL(router.visit.mock.calls.at(-1)[0]);
  expect(Object.fromEntries(target.searchParams)).toEqual({ room: 'all', show_hidden: 'true' });

  await fireEvent.click(screen.getByRole('button', { name: /Work/ }));
  target = new URL(router.visit.mock.calls.at(-1)[0]);
  expect(Object.fromEntries(target.searchParams)).toEqual({ room: 'all', tag: 'work' });

  visit('/accounts/house/chats?room=all&show_hidden=true&tag=work', { visual_tags: visualTags });
  await tick();
  const link = new URL(screen.getByRole('link', { name: /One/ }).href);
  expect(link.searchParams.get('show_hidden')).toBe('true');
  expect(link.searchParams.get('tag')).toBe('work');

  await fireEvent.click(screen.getByRole('button', { name: 'Stop showing only Work' }));
  target = new URL(router.visit.mock.calls.at(-1)[0]);
  expect(Object.fromEntries(target.searchParams)).toEqual({ room: 'all', show_hidden: 'true' });
});

test('counts hidden conversations with an open red eye, and only those', async () => {
  visit('/accounts/house/chats', {
    hidden_chat_ids: ['h1', 'h2', 'h3'],
    reply_attention: { chats: { h1: 2, h3: 1, shown: 4 } },
  });
  render(ChatList, { accountId: 'house' });
  expect(screen.getByTestId('chat-filter-trigger')).toHaveAccessibleName(
    'Filter conversations, 2 hidden waiting on you'
  );
  await openFilter();
  expect(screen.getByTestId('hidden-attention-count')).toHaveTextContent('2');

  visit('/accounts/house/chats', { hidden_chat_ids: ['h2'], reply_attention: { chats: { h1: 2 } } });
  await tick();
  expect(screen.queryByTestId('hidden-attention-count')).not.toBeInTheDocument();
});

test('visually distinguishes hidden rows from normal and archived rows', () => {
  const hidingTag = { id: 'done', label: 'Done', icon: 'Checks', colour: 'green', hides_from_list: true };
  const visibleTag = { id: 'work', label: 'Work', icon: 'Wrench', colour: 'blue', hides_from_list: false };
  render(ChatList, {
    accountId: 'house',
    chats: [
      { id: 'normal', title: 'Normal thread', visual_tag: visibleTag },
      { id: 'hidden', title: 'Hidden thread', visual_tag: hidingTag },
      { id: 'archived', title: 'Archived thread', archived: true },
      { id: 'both', title: 'Hidden and archived', archived: true, visual_tag: hidingTag },
    ],
  });

  const normalLink = screen.getByRole('link', { name: /Normal thread/ });
  const hiddenLink = screen.getByRole('link', { name: /Hidden thread/ });
  const archivedLink = screen.getByRole('link', { name: /Archived thread/ });
  const bothLink = screen.getByRole('link', { name: /Hidden and archived/ });

  expect(normalLink.className).not.toMatch(/opacity-(50|70)/);
  expect(normalLink.querySelector('[data-testid="chat-hidden-indicator"]')).toBeNull();

  expect(hiddenLink.className).toContain('opacity-70');
  expect(hiddenLink.className).not.toContain('opacity-50');
  expect(hiddenLink.querySelector('[data-testid="chat-hidden-indicator"]')).not.toBeNull();

  expect(archivedLink.className).toContain('opacity-50');
  expect(archivedLink.className).not.toContain('opacity-70');
  expect(archivedLink.querySelector('[data-testid="chat-hidden-indicator"]')).toBeNull();

  expect(bothLink.className).toContain('opacity-50');
  expect(bothLink.className).not.toContain('opacity-70');
  expect(bothLink.querySelector('[data-testid="chat-hidden-indicator"]')).not.toBeNull();
});

test.each([
  ['work', 'work'],
  ['all', 'all'],
  [undefined, 'main'],
])('New chat opens in the room this tab shows (%s)', async (current_room, room) => {
  visit('/accounts/house/chats', { current_room });
  render(ChatList, { accountId: 'house' });
  await fireEvent.click(screen.getByRole('button', { name: 'New chat' }));
  expect(router.visit).toHaveBeenLastCalledWith(`/accounts/house/chats/new?room=${room}`);
});
