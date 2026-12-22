import { render } from '@testing-library/svelte';
import { expect, test, vi } from 'vitest';
import ChatList from '../../../pages/chats/ChatList.svelte';

const { subscribe } = vi.hoisted(() => ({ subscribe: vi.fn(() => vi.fn()) }));
vi.mock('$lib/cable', () => ({ subscribeToModel: subscribe }));

test('the sidebar subscribes without an open chat and cleans up when switching accounts or unmounting', async () => {
  const { rerender, unmount } = render(ChatList, { accountId: 'first', chats: [] });
  expect(subscribe).toHaveBeenLastCalledWith('Account', 'first', [
    'chats',
    'hidden_chat_ids',
    'visual_tags',
    'rooms',
    'current_room',
    'room_chat_counts',
    'room_pins',
  ]);
  const stopFirst = subscribe.mock.results[0].value;
  await rerender({ accountId: 'second', chats: [] });
  expect(stopFirst).toHaveBeenCalledOnce();
  expect(subscribe).toHaveBeenLastCalledWith('Account', 'second', [
    'chats',
    'hidden_chat_ids',
    'visual_tags',
    'rooms',
    'current_room',
    'room_chat_counts',
    'room_pins',
  ]);
  const stopSecond = subscribe.mock.results.at(-1).value;
  unmount();
  expect(stopSecond).toHaveBeenCalledOnce();
});
