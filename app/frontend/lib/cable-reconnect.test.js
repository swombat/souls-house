import { expect, test, vi } from 'vitest';
import { router, routerListeners } from '@inertiajs/svelte';
import { reloadProps, subscribeToModel } from './cable';

const { create } = vi.hoisted(() => ({ create: vi.fn(() => ({ unsubscribe: vi.fn() })) }));
vi.mock('@rails/actioncable', () => ({ createConsumer: () => ({ subscriptions: { create } }) }));

test('cross-account subscription counts catch up in one narrow reload on every reconnect', () => {
  vi.useFakeTimers();
  router.reload.mockClear();
  const cleanups = ['first', 'second'].map((id) =>
    subscribeToModel('Account', id, ['accounts', 'expired_subscriptions'])
  );
  const callbacks = create.mock.calls.slice(-2).map(([, callbacks]) => callbacks);
  for (let connection = 0; connection < 2; connection += 1) {
    router.reload.mockClear();
    callbacks.forEach((callback) => callback.connected());
    vi.advanceTimersByTime(300);
    expect(router.reload).toHaveBeenCalledOnce();
    expect(router.reload).toHaveBeenCalledWith(
      expect.objectContaining({
        only: ['accounts', 'expired_subscriptions'],
        preserveState: true,
        preserveScroll: true,
        preserveUrl: true,
      })
    );
  }
  cleanups.forEach((cleanup) => cleanup());
  vi.useRealTimers();
});

test('account sidebar catches up on connect/reconnect and receives lifecycle broadcasts', () => {
  vi.useFakeTimers();
  const unsubscribe = subscribeToModel('Account', 'account', ['chats']);
  const callbacks = create.mock.calls.at(-1)[1];
  callbacks.connected();
  vi.advanceTimersByTime(300);
  expect(router.reload).toHaveBeenLastCalledWith(
    expect.objectContaining({ only: ['chats'], preserveState: true, preserveScroll: true, preserveUrl: true })
  );
  router.reload.mockClear();
  callbacks.received({ action: 'refresh', prop: 'chats' });
  vi.advanceTimersByTime(300);
  expect(router.reload).toHaveBeenCalledOnce();
  unsubscribe();
  expect(create.mock.results.at(-1).value.unsubscribe).toHaveBeenCalledOnce();
  vi.useRealTimers();
});

test('room navigation catches up on connect and reconnect using only its mapped props', () => {
  vi.useFakeTimers();
  router.reload.mockClear();
  const unsubscribe = subscribeToModel('RoomNavigation', 'account', ['rooms', 'current_room']);
  const callbacks = create.mock.calls.at(-1)[1];
  for (let connection = 0; connection < 2; connection += 1) {
    router.reload.mockClear();
    callbacks.connected();
    vi.advanceTimersByTime(300);
    expect(router.reload).toHaveBeenCalledOnce();
    expect(router.reload).toHaveBeenCalledWith(
      expect.objectContaining({
        only: ['rooms', 'current_room'],
        preserveState: true,
        preserveScroll: true,
        preserveUrl: true,
      })
    );
  }
  router.reload.mockClear();
  callbacks.received({ action: 'refresh' });
  vi.advanceTimersByTime(300);
  expect(router.reload).toHaveBeenCalledOnce();
  expect(router.reload).toHaveBeenCalledWith(expect.objectContaining({ only: ['rooms', 'current_room'] }));
  unsubscribe();
  vi.useRealTimers();
});

test.each([
  'RoomActivity',
  'FieldActivity',
  'FieldVoiceActivity',
  'FieldTweetStream',
  'GuestDirectory',
  'GuestDiscovery',
  'RhythmActivity',
  'IntegrationStatus',
  'ComputerStatus',
  'ProviderPresentation',
  'TelegramPresentation',
  'HomeResidentRoster',
  'GlossaryActivity',
  'AccountCostActivity',
])('%s catches up on connect and every reconnect', (model) => {
  vi.useFakeTimers();
  router.reload.mockClear();
  const unsubscribe = subscribeToModel(model, 'account', ['live_props']);
  const callbacks = create.mock.calls.at(-1)[1];
  // A run that finished while disconnected leaves no broadcast to replay.
  callbacks.connected();
  vi.advanceTimersByTime(300);
  expect(router.reload).toHaveBeenLastCalledWith(expect.objectContaining({ only: ['live_props'] }));
  router.reload.mockClear();
  callbacks.connected();
  vi.advanceTimersByTime(300);
  expect(router.reload).toHaveBeenCalledWith(expect.objectContaining({ only: ['live_props'] }));
  unsubscribe();
  router.reload.mockReset();
  vi.useRealTimers();
});

test.each([
  ['provider_subscription', 'can_manage_provider_subscription'],
  ['subscription_agents', 'can_manage_ai_credentials'],
])('provider presentation catch-up reloads only %j and its permission prop, never on an idle timer', (...props) => {
  vi.useFakeTimers();
  router.reload.mockReset();
  const unsubscribe = subscribeToModel('ProviderPresentation', 'account', props);
  const callbacks = create.mock.calls.at(-1)[1];
  for (let connection = 0; connection < 2; connection++) {
    callbacks.connected();
    vi.advanceTimersByTime(300);
    expect(router.reload).toHaveBeenCalledWith(
      expect.objectContaining({
        only: props,
        preserveState: true,
        preserveScroll: true,
        preserveUrl: true,
      })
    );
    router.reload.mockClear();
    vi.advanceTimersByTime(60000);
    expect(router.reload).not.toHaveBeenCalled();
  }
  callbacks.received({ action: 'refresh' });
  vi.advanceTimersByTime(300);
  expect(router.reload).toHaveBeenCalledWith(expect.objectContaining({ only: props }));
  unsubscribe();
  vi.useRealTimers();
});

test('discovery marker bursts reload candidates only and coalesce with the existing directory', () => {
  vi.useFakeTimers();
  router.reload.mockClear();
  const discovery = subscribeToModel('GuestDiscovery', 'self', ['guest_candidates']);
  const discoveryCallbacks = create.mock.calls.at(-1)[1];
  const directoryProps = ['guest_memberships', 'away_memberships', 'guest_candidates', 'can_end_guest_memberships'];
  const directory = subscribeToModel('GuestDirectory', 'viewed', directoryProps);
  const directoryCallbacks = create.mock.calls.at(-1)[1];
  discoveryCallbacks.connected();
  discoveryCallbacks.received({ action: 'refresh' });
  discoveryCallbacks.received({ action: 'refresh' });
  vi.advanceTimersByTime(300);
  expect(router.reload).toHaveBeenCalledOnce();
  expect(router.reload).toHaveBeenLastCalledWith(
    expect.objectContaining({ only: ['guest_candidates'], preserveState: true, preserveScroll: true })
  );
  router.reload.mockClear();
  discoveryCallbacks.received({ action: 'refresh' });
  directoryCallbacks.received({ action: 'refresh' });
  vi.advanceTimersByTime(300);
  expect(router.reload).toHaveBeenCalledOnce();
  expect(router.reload.mock.calls[0][0].only.sort()).toEqual([...directoryProps].sort());
  discovery();
  directory();
  vi.useRealTimers();
});

test('a navigation cancels an in-flight background refresh and re-queues it against the new page', () => {
  vi.useFakeTimers();
  const cancel = vi.fn();
  router.reload.mockImplementation((options) => {
    options.onCancelToken({ cancel });
    cancel.mockImplementation(() => options.onCancel());
  });
  reloadProps(['accounts']);
  vi.advanceTimersByTime(300);
  expect(router.reload).toHaveBeenCalledOnce();

  const fireBefore = (async) =>
    routerListeners.before.forEach((listener) => listener({ detail: { visit: { async } } }));
  fireBefore(true);
  expect(cancel).not.toHaveBeenCalled();
  fireBefore(false);
  expect(cancel).toHaveBeenCalledOnce();

  router.reload.mockReset();
  vi.advanceTimersByTime(300);
  expect(router.reload).toHaveBeenCalledWith(expect.objectContaining({ only: ['accounts'], preserveUrl: true }));
  vi.useRealTimers();
});

test('a refresh requested while a visit is in flight waits for the visit to finish', () => {
  vi.useFakeTimers();
  router.reload.mockReset();
  const fire = (type, async) => routerListeners[type].forEach((listener) => listener({ detail: { visit: { async } } }));
  fire('start', false);
  reloadProps(['selected_account']);
  vi.advanceTimersByTime(300);
  expect(router.reload).not.toHaveBeenCalled();
  fire('finish', false);
  vi.advanceTimersByTime(300);
  expect(router.reload).toHaveBeenCalledWith(expect.objectContaining({ only: ['selected_account'] }));
  vi.useRealTimers();
});

// Field recordings: transcription finishes on the server and is broadcast once. A page that
// subscribes after that broadcast, or was disconnected when it went out, must still leave
// "Transcribing…" without a manual refresh. The catch-up is one reload per (re)connect.
test('a field recording that finished before the page subscribed is caught up on connect', () => {
  vi.useFakeTimers();
  router.reload.mockReset();
  const unsubscribe = subscribeToModel('FieldRecording', 'r1', ['recording', 'speakers']);
  const callbacks = create.mock.calls.at(-1)[1];
  expect(create.mock.calls.at(-1)[0]).toEqual({ channel: 'SyncChannel', model: 'FieldRecording', id: 'r1' });
  // No broadcast arrives (it went out before the subscription); connecting alone reloads.
  callbacks.connected();
  vi.advanceTimersByTime(300);
  expect(router.reload).toHaveBeenCalledOnce();
  expect(router.reload).toHaveBeenLastCalledWith(
    expect.objectContaining({ only: ['recording', 'speakers'], preserveState: true, preserveUrl: true })
  );
  unsubscribe();
  vi.useRealTimers();
});

test('a field recording that finished during a disconnect is caught up on reconnect, without polling', () => {
  vi.useFakeTimers();
  router.reload.mockReset();
  const unsubscribe = subscribeToModel('FieldRecording', 'r2', ['recording', 'speakers']);
  const callbacks = create.mock.calls.at(-1)[1];
  callbacks.connected();
  vi.advanceTimersByTime(300);
  router.reload.mockReset();

  callbacks.disconnected();
  // The completion broadcast is missed while disconnected; nothing reloads on a timer.
  vi.advanceTimersByTime(60_000);
  expect(router.reload).not.toHaveBeenCalled();

  callbacks.connected();
  vi.advanceTimersByTime(300);
  expect(router.reload).toHaveBeenCalledOnce();
  expect(router.reload).toHaveBeenLastCalledWith(expect.objectContaining({ only: ['recording', 'speakers'] }));
  router.reload.mockReset();
  vi.advanceTimersByTime(60_000);
  expect(router.reload).not.toHaveBeenCalled();
  unsubscribe();
  vi.useRealTimers();
});

test('a computer that reconnects while the Computers page is subscribed reloads only its devices', () => {
  vi.useFakeTimers();
  router.reload.mockReset();
  const unsubscribe = subscribeToModel('ComputerStatus', 'account', ['devices']);
  const callbacks = create.mock.calls.at(-1)[1];
  callbacks.received({ action: 'refresh' });
  vi.advanceTimersByTime(300);
  expect(router.reload).toHaveBeenCalledOnce();
  expect(router.reload).toHaveBeenCalledWith(expect.objectContaining({ only: ['devices'] }));
  unsubscribe();
  router.reload.mockReset();
  vi.useRealTimers();
});

test('a chat broadcast asks for costs only while their drawer is open', () => {
  vi.useFakeTimers();
  let open = false;
  const unsubscribe = subscribeToModel('Chat', 'chat-costs', ['messages', () => (open ? ['cost_breakdown'] : [])]);
  const callbacks = create.mock.calls.at(-1)[1];
  const onlyOfLastReload = () => router.reload.mock.calls.at(-1)[0].only;

  router.reload.mockClear();
  callbacks.connected();
  vi.advanceTimersByTime(300);
  expect(onlyOfLastReload()).toEqual(['messages']);

  router.reload.mockClear();
  callbacks.received({ action: 'refresh' });
  vi.advanceTimersByTime(300);
  expect(onlyOfLastReload()).toEqual(['messages']);

  open = true;
  router.reload.mockClear();
  callbacks.received({ action: 'refresh' });
  vi.advanceTimersByTime(300);
  expect(onlyOfLastReload()).toEqual(['messages', 'cost_breakdown']);

  open = false;
  router.reload.mockClear();
  callbacks.received({ action: 'refresh' });
  vi.advanceTimersByTime(300);
  expect(onlyOfLastReload()).toEqual(['messages']);
  unsubscribe();
  vi.useRealTimers();
});
