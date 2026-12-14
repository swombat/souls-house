import { describe, expect, test, vi } from 'vitest';
import { buildChatSubscriptions, chatSyncSignature, createCostsLoader } from './chat-sync-subscriptions';

describe('chat sync subscriptions', () => {
  test('leaves the account subscription to the sidebar when no chat is open', () => {
    expect(buildChatSubscriptions({ account: { id: 12 }, chat: null })).toEqual({});
  });

  test('subscribes to chat messages and active whiteboard when present', () => {
    expect(
      buildChatSubscriptions({
        account: { id: 12 },
        chat: { id: 34, active_whiteboard: { id: 56 } },
      })
    ).toEqual({
      'Chat:34': ['chat', 'messages', 'runtime_interactions', 'agents', 'addable_agents', expect.any(Function)],
      'Chat:34:messages': 'messages',
      'Account:12': ['voice_mode'],
      'GuestDirectory:12': ['agents', 'available_agents', 'addable_agents'],
      'HomeResidentRoster:12': ['agents', 'available_agents', 'addable_agents'],
      'Whiteboard:56': ['chat', 'messages'],
    });
  });

  test('new messages do not reconnect unchanged channels', () => {
    const context = { account: { id: 12 }, chat: { id: 34 } };
    expect(chatSyncSignature({ ...context, recentMessages: [{ id: 1 }] })).toBe(
      chatSyncSignature({ ...context, recentMessages: [{ id: 1 }, { id: 2 }] })
    );
  });

  test('account, chat and whiteboard identity changes reconnect channels', () => {
    const context = { account: { id: 12 }, chat: { id: 34 } };
    const initial = chatSyncSignature(context);
    expect(chatSyncSignature({ ...context, account: { id: 13 } })).not.toBe(initial);
    expect(chatSyncSignature({ ...context, chat: { id: 35 } })).not.toBe(initial);
    expect(chatSyncSignature({ ...context, chat: null })).not.toBe(initial);
    const withBoard = { ...context, chat: { id: 34, active_whiteboard: { id: 56 } } };
    expect(chatSyncSignature(withBoard)).not.toBe(initial);
    expect(chatSyncSignature({ ...context, chat: { id: 34, active_whiteboard: { id: 57 } } })).not.toBe(
      chatSyncSignature(withBoard)
    );
  });
});

test('the chat subscription asks for costs only while their drawer is open', () => {
  let open = false;
  const subscriptions = buildChatSubscriptions({
    account: { id: 'acct' },
    chat: { id: 'chat' },
    costsOpen: () => open,
  });
  const resolve = (props) => [].concat(props).flatMap((prop) => (typeof prop === 'function' ? prop() : [prop]));
  for (const props of Object.values(subscriptions)) expect(resolve(props)).not.toContain('cost_breakdown');
  open = true;
  expect(resolve(subscriptions['Chat:chat'])).toContain('cost_breakdown');
  open = false;
  expect(resolve(subscriptions['Chat:chat'])).not.toContain('cost_breakdown');
});

test('the costs drawer loads its breakdown on each closed-to-open change and never while shut', () => {
  const reload = vi.fn();
  const sync = createCostsLoader(reload);
  sync(false);
  expect(reload).not.toHaveBeenCalled();
  sync(true);
  sync(true);
  expect(reload).toHaveBeenCalledTimes(1);
  expect(reload).toHaveBeenLastCalledWith(['cost_breakdown']);
  sync(false);
  sync(false);
  expect(reload).toHaveBeenCalledTimes(1);
  sync(true);
  expect(reload).toHaveBeenCalledTimes(2);
});
