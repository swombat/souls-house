import { cleanup, fireEvent, render, screen } from '@testing-library/svelte';
import { afterEach, expect, test, vi } from 'vitest';
import EditResident from './edit.svelte';

vi.mock('$lib/cable', () => ({ subscribeToModel: vi.fn(() => vi.fn()) }));
afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

const subscription = {
  id: 'resident',
  name: 'Resident',
  provider: 'anthropic',
  provider_name: 'Claude',
  available: false,
  connection: { status: 'expired' },
};

test('owners never see the Hosting tab; an old ?tab=hosting link lands on Settings with the subscription', () => {
  render(EditResident, {
    account: { id: 'first' },
    agent: { id: 'resident', name: 'Resident', runtime: 'external', health_state: 'healthy' },
    provider_subscription: subscription,
    active_tab: 'hosting',
  });
  expect(screen.queryByRole('button', { name: /Hosting/ })).toBeNull();
  expect(screen.getByText('Claude Code clamping')).toBeInTheDocument();
  expect(screen.queryByTestId('runtime-status')).toBeNull();
});

test('site admins still get the Hosting tab', () => {
  render(EditResident, {
    account: { id: 'first' },
    agent: { id: 'resident', name: 'Resident', runtime: 'external' },
    can_view_hosting: true,
    active_tab: 'settings',
  });
  expect(screen.getByRole('button', { name: /Hosting/ })).toBeInTheDocument();
});

test('an unhealthy resident shows a plain status line, and Restart only for the owner', async () => {
  const props = {
    account: { id: 'first' },
    agent: {
      id: 'resident',
      name: 'Resident',
      runtime: 'external',
      health_state: 'unhealthy',
      sandbox_last_error: 'container exited 137',
    },
    sandbox_recreation_url: '/accounts/first/agents/resident/sandbox_recreation',
    active_tab: 'settings',
  };
  const view = render(EditResident, props);
  expect(screen.getByText("Resident isn't responding right now.")).toBeInTheDocument();
  expect(screen.getByText('container exited 137')).toBeInTheDocument();
  expect(screen.queryByRole('button', { name: 'Restart' })).toBeNull();
  await view.rerender({ ...props, can_restart_runtime: true });
  expect(screen.getByRole('button', { name: 'Restart' })).toBeInTheDocument();
});

test('a deprecated resident says so on Settings, with no Restart', () => {
  render(EditResident, {
    account: { id: 'first' },
    agent: { id: 'resident', name: 'Resident', runtime: 'deprecated', deprecated: true, health_state: 'unhealthy' },
    can_restart_runtime: true,
    sandbox_recreation_url: '/x',
    active_tab: 'settings',
  });
  expect(screen.getByText(/has no supported harness and cannot respond/)).toBeInTheDocument();
  expect(screen.queryByRole('button', { name: 'Restart' })).toBeNull();
});

test('a live refresh that turns admin off does not make a stale form send it back on', async () => {
  const { useForm } = await import('@inertiajs/svelte');
  const { get } = await import('svelte/store');
  const props = {
    account: { id: 'first' },
    agent: { id: 'resident', name: 'Resident', runtime: 'external', account_admin: true },
    can_manage_account_admin: true,
    active_tab: 'settings',
  };
  const view = render(EditResident, props);
  const store = useForm.mock.results.at(-1).value;
  expect(get(store).agent.account_admin).toBe(true);

  // Revoked in another tab; the cable reload refreshes props, the form keeps its state.
  await view.rerender({ ...props, agent: { ...props.agent, account_admin: false } });
  get(store).agent.name = 'Resident renamed';
  await fireEvent.submit(document.querySelector('form'));

  const form = get(store);
  expect(form.patch).toHaveBeenCalled();
  const transform = form.transform.mock.calls.at(-1)[0];
  const sent = transform({ agent: form.agent });
  expect(sent.agent).not.toHaveProperty('account_admin');
  expect(sent.agent.name).toBe('Resident renamed');
});
