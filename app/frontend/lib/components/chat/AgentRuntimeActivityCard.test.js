import { fireEvent, render, screen, within } from '@testing-library/svelte';
import { tick } from 'svelte';
import AgentRuntimeActivityCard from './AgentRuntimeActivityCard.svelte';

const base = {
  id: 'a',
  run_id: 'run',
  agent_name: 'Resident',
  active: true,
  status: 'running',
  status_label: 'is working',
  created_at: '2026-09-06T10:00:00Z',
  server_time: '2026-09-06T10:00:00Z',
  reporter_health: 'live',
  last_report_at: '2026-09-06T10:00:00Z',
  events: [],
};

const withCommands = {
  ...base,
  narration_shared: true,
  snapshot: {
    narration_capability: 'supported',
    commentary: 'Checking the configuration.',
    operations: { command: { label: 'cat config/settings.yml' } },
  },
  events: [
    { id: '1', type: 'commentary.completed', data: { text: 'First I checked the tests.' } },
    { id: '2', type: 'tool.finished', data: { label: 'git status', outcome: 'completed' } },
    { id: '3', type: 'warning', data: {} },
  ],
};

test('a queued runtime that has never reported is waiting, not interrupted', () => {
  render(AgentRuntimeActivityCard, {
    interaction: { ...base, status: 'queued', reporter_health: 'connecting', last_report_at: null },
  });
  expect(screen.queryByText(/Live updates interrupted/)).not.toBeInTheDocument();
  expect(screen.queryByRole('status')).not.toBeInTheDocument();
});

test('one compact silence line ages without polling, resets on replies, and disappears at completion', async () => {
  vi.useFakeTimers({ toFake: ['setInterval', 'clearInterval', 'performance', 'Date'] });
  vi.setSystemTime(new Date('2030-01-01T00:00:00Z')); // Deliberately unlike the server clock.
  try {
    const interaction = {
      ...base,
      narration_shared: true,
      started_at: '2026-10-12T10:00:00Z',
      server_time: '2026-10-12T10:01:59Z',
      last_resident_post_at: null,
      reporter_health: 'live',
      last_report_at: '2026-10-12T10:01:59Z',
    };
    const { container, rerender, unmount } = render(AgentRuntimeActivityCard, { interaction });
    expect(screen.queryByRole('status')).not.toBeInTheDocument();
    await vi.advanceTimersByTimeAsync(1000);
    await tick();
    expect(screen.getAllByRole('status')).toHaveLength(1);
    expect(screen.getByRole('status')).toBeVisible();
    expect(screen.getByRole('status')).toHaveTextContent(
      '2 min since run start · no resident post yet · runtime active'
    );
    expect(container.querySelector('details').open).toBe(false);
    await vi.advanceTimersByTimeAsync(30000);
    await tick();
    expect(screen.getByRole('status')).toHaveTextContent('runtime contact uncertain');
    expect(screen.queryByText(/Live updates interrupted/)).not.toBeInTheDocument();
    await rerender({ interaction: { ...interaction, revision: 2 } });
    expect(screen.getByRole('status')).toHaveTextContent('runtime contact uncertain');
    await vi.advanceTimersByTimeAsync(60000);
    await tick();
    expect(screen.getByRole('status')).toHaveTextContent('3 min since run start');
    const replied = {
      ...interaction,
      server_time: '2026-10-12T10:03:30Z',
      last_resident_post_at: '2026-10-12T10:03:30Z',
      last_report_at: '2026-10-12T10:03:30Z',
    };
    await rerender({ interaction: replied });
    expect(screen.queryByRole('status')).not.toBeInTheDocument();
    await vi.advanceTimersByTimeAsync(120000);
    await tick();
    expect(screen.getByRole('status')).toHaveTextContent('Last resident update: 2 min ago');
    await rerender({ interaction: { ...replied, active: false, status: 'completed' } });
    expect(screen.queryByRole('status')).not.toBeInTheDocument();
    unmount();
    expect(vi.getTimerCount()).toBe(0);
  } finally {
    vi.useRealTimers();
  }
});

test('legacy invocations retain duration and contact behavior without a silence indicator', async () => {
  vi.useFakeTimers({ toFake: ['Date'] });
  vi.setSystemTime(new Date('2026-10-12T10:03:00Z'));
  try {
    const interaction = {
      ...base,
      run_id: null,
      server_time: undefined,
      started_at: '2026-10-12T10:00:00Z',
      reporter_health: 'connecting',
      last_report_at: null,
    };
    const { rerender, unmount } = render(AgentRuntimeActivityCard, { interaction });
    expect(screen.getByText(/180s/)).toBeInTheDocument();
    expect(screen.queryByRole('status')).not.toBeInTheDocument();
    expect(screen.queryByText(/Live updates interrupted/)).not.toBeInTheDocument();
    await rerender({ interaction: { ...interaction, last_report_at: '2026-10-12T10:02:00Z' } });
    expect(screen.getByText(/Live updates interrupted/)).toBeInTheDocument();
    expect(screen.queryByRole('status')).not.toBeInTheDocument();
    unmount();
  } finally {
    vi.useRealTimers();
  }
});

test('turning narration sharing off removes the elapsed-time indicator, including after quiet completion', async () => {
  const interaction = {
    ...base,
    narration_shared: true,
    started_at: '2026-09-06T09:55:00Z',
  };
  const { rerender } = render(AgentRuntimeActivityCard, { interaction });
  expect(screen.getByRole('status')).toHaveTextContent('5 min since run start');
  await rerender({ interaction: { ...interaction, narration_shared: false } });
  expect(screen.queryByRole('status')).not.toBeInTheDocument();
  await rerender({ interaction: { ...interaction, narration_shared: false, active: false, status: 'completed' } });
  expect(screen.queryByRole('status')).not.toBeInTheDocument();
});

test('narration stays visible while live commands and command history are expandable', async () => {
  const { rerender } = render(AgentRuntimeActivityCard, { interaction: withCommands });
  expect(screen.getByText('Checking the configuration.')).toBeVisible();
  expect(screen.getByText('First I checked the tests.')).toBeVisible();
  expect(screen.getByText('Activity detail unavailable')).toBeVisible();
  expect(screen.queryByText('cat config/settings.yml…')).not.toBeInTheDocument();
  expect(screen.queryByText('git status · completed')).not.toBeInTheDocument();
  await fireEvent.click(screen.getByRole('button', { name: 'Show commands', expanded: false }));
  expect(screen.getByText('cat config/settings.yml…')).toBeVisible();
  expect(screen.getByText('git status · completed')).toBeVisible();
  await rerender({ interaction: { ...withCommands, revision: 2 } });
  expect(screen.getByRole('button', { name: 'Hide commands', expanded: true })).toBeVisible();
  await fireEvent.click(screen.getByRole('button', { name: 'Hide commands' }));
  expect(screen.queryByText('git status · completed')).not.toBeInTheDocument();
});

test.each(['supported', 'unsupported', 'unknown', undefined])(
  'keeps commands compact when narration is %s and none has arrived',
  async (capability) => {
    const { container } = render(AgentRuntimeActivityCard, {
      interaction: {
        ...withCommands,
        snapshot: { ...withCommands.snapshot, narration_capability: capability, commentary: null },
        events: withCommands.events.filter((event) => event.type !== 'commentary.completed'),
      },
    });
    expect(screen.queryByText('cat config/settings.yml…')).not.toBeInTheDocument();
    expect(screen.queryByText('git status · completed')).not.toBeInTheDocument();
    const details = container.querySelector('details');
    expect(details.open).toBe(false);
    details.open = true;
    await fireEvent(details, new Event('toggle'));
    await fireEvent.click(screen.getByRole('button', { name: 'Show commands', expanded: false }));
    expect(screen.getByText('cat config/settings.yml…')).toBeVisible();
    expect(screen.getByText('git status · completed')).toBeVisible();
  }
);

test('keeps commands compact and expandable for opted-out residents', async () => {
  render(AgentRuntimeActivityCard, { interaction: { ...withCommands, narration_shared: false } });
  expect(screen.queryByText('cat config/settings.yml…')).not.toBeInTheDocument();
  await fireEvent.click(screen.getByRole('button', { name: 'Show commands', expanded: false }));
  expect(screen.getByText('cat config/settings.yml…')).toBeVisible();
});

test('received narration takes precedence over stale capability metadata', async () => {
  const waiting = {
    ...withCommands,
    snapshot: { ...withCommands.snapshot, narration_capability: 'unsupported', commentary: null },
    events: [],
  };
  const { rerender } = render(AgentRuntimeActivityCard, { interaction: waiting });
  expect(screen.queryByText('cat config/settings.yml…')).not.toBeInTheDocument();
  await rerender({ interaction: { ...waiting, events: [withCommands.events[0]] } });
  expect(screen.getByText('First I checked the tests.')).toBeVisible();
  expect(screen.queryByText('cat config/settings.yml…')).not.toBeInTheDocument();
  expect(screen.getByRole('button', { name: 'Show commands' })).toBeVisible();
});

test('minimises on completion, remains present and can be expanded again', async () => {
  const { container, rerender } = render(AgentRuntimeActivityCard, { interaction: withCommands });
  const details = container.querySelector('details');
  expect(details.open).toBe(true);
  await rerender({
    interaction: {
      ...base,
      active: false,
      status: 'completed',
      status_label: 'finished',
      reply_label: '2 replies posted',
    },
  });
  expect(details.open).toBe(false);
  expect(screen.getByTestId('runtime-activity-card')).toBeInTheDocument();
  expect(screen.getByText(/2 replies posted/)).toBeInTheDocument();
  // jsdom does not implement the browser's native summary toggle default.
  details.open = true;
  await fireEvent(details, new Event('toggle'));
  expect(details.open).toBe(true);
});

test('completed cards start minimised and never expose diagnostic fields', () => {
  const { container } = render(AgentRuntimeActivityCard, {
    interaction: {
      ...base,
      active: false,
      status: 'completed',
      stdout: 'SECRET',
      stderr: 'SECRET',
      error_message: 'SECRET',
    },
  });
  expect(container.querySelector('details').open).toBe(false);
  expect(container.textContent).not.toContain('SECRET');
});

test('shows provider absence and lost reporting separately from execution failure', () => {
  render(AgentRuntimeActivityCard, {
    interaction: { ...base, reporter_health: 'stale', snapshot: { narration_capability: 'unsupported' } },
  });
  expect(screen.getByText(/Live updates interrupted/)).toBeInTheDocument();
  expect(screen.getByText(/Narration isn't available/)).toBeInTheDocument();
  expect(screen.getByText('is working')).toBeInTheDocument();
});

test('only narration automatically expands a working card and preserves manual collapse on updates', async () => {
  const { container, rerender } = render(AgentRuntimeActivityCard, { interaction: base });
  const details = container.querySelector('details');
  expect(details.open).toBe(false);
  await rerender({ interaction: { ...base, snapshot: { operations: withCommands.snapshot.operations } } });
  expect(details.open).toBe(false);
  await rerender({ interaction: withCommands });
  expect(details.open).toBe(true);
  details.open = false;
  await fireEvent(details, new Event('toggle'));
  await rerender({ interaction: { ...withCommands, revision: 3 } });
  expect(details.open).toBe(false);
});

test('historical narration does not expand a completed card', () => {
  const { container } = render(AgentRuntimeActivityCard, { interaction: { ...withCommands, active: false } });
  expect(container.querySelector('details').open).toBe(false);
});

test.each(['violet', 'emerald'])('keeps the %s resident background when work finishes', async (colour) => {
  const interaction = { ...withCommands, agent_colour: colour };
  const { container, rerender } = render(AgentRuntimeActivityCard, { interaction });
  const details = container.querySelector('details');
  expect(details).toHaveClass(`bg-${colour}-100`, `dark:bg-${colour}-900`);
  expect(details).not.toHaveClass('bg-muted/20');
  await rerender({ interaction: { ...interaction, active: false, status: 'completed' } });
  expect(details.open).toBe(false);
  expect(details).toHaveClass(`bg-${colour}-100`, `dark:bg-${colour}-900`);
});

test('uses a neutral background when no resident colour is available', () => {
  const { container } = render(AgentRuntimeActivityCard, { interaction: base });
  expect(container.querySelector('details')).toHaveClass('bg-muted/20');
});

test('historical completed cards use the resident background immediately', () => {
  const { container } = render(AgentRuntimeActivityCard, {
    interaction: { ...base, agent_colour: 'violet', active: false, status: 'completed' },
  });
  expect(container.querySelector('details')).toHaveClass('bg-violet-100', 'dark:bg-violet-900');
});

test('helper activity stays compact and narration opt-out hides all helper UI', async () => {
  const interaction = {
    ...base,
    narration_shared: true,
    snapshot: {
      subagents: [{ ordinal: 1, nickname: 'Donny', model: 'gpt-6.1-sol', status: 'running' }],
      subagents_overflow: 4,
    },
  };
  const { container, rerender } = render(AgentRuntimeActivityCard, { interaction });
  expect(container.querySelector('details').open).toBe(false);
  expect(screen.getByRole('img', { name: 'Donny · Working' })).toBeVisible();
  await rerender({ interaction: { ...interaction, narration_shared: false } });
  expect(screen.queryByRole('img', { name: /Donny/ })).not.toBeInTheDocument();
  expect(container.textContent).not.toContain('Donny');
  expect(container.textContent).not.toContain('+4 more');
});

test("a stated quiet reason sits collapsed under a finished card, labelled as the resident's own account", async () => {
  const finished = {
    ...base,
    active: false,
    status: 'completed',
    status_label: 'finished',
    reply_label: 'No linked reply',
    narration_shared: false,
    quiet_reason: { text: 'Mira already answered; nothing to add.', at: '2026-09-06T10:01:00Z' },
  };
  const { container } = render(AgentRuntimeActivityCard, { interaction: finished });
  const details = container.querySelector('details');
  expect(details.open).toBe(false);
  expect(screen.getByTestId('quiet-reason-hint')).toHaveTextContent('gave a reason');
  expect(screen.getByTestId('quiet-reason')).not.toBeVisible();
  await fireEvent.click(container.querySelector('summary'));
  expect(screen.getByTestId('quiet-reason')).toBeVisible();
  expect(screen.getByTestId('quiet-reason')).toHaveTextContent("Resident's own account, not verified");
  expect(screen.getByTestId('quiet-reason')).toHaveTextContent('Mira already answered; nothing to add.');
  // The narration gate is unchanged: the reason is not narration.
  expect(screen.getByText("Working narration isn't shared.")).toBeInTheDocument();
});

test('without a stated reason the finished card stays neutral', () => {
  render(AgentRuntimeActivityCard, {
    interaction: { ...base, active: false, status: 'completed', status_label: 'finished', quiet_reason: null },
  });
  expect(screen.queryByTestId('quiet-reason-hint')).not.toBeInTheDocument();
  expect(screen.queryByTestId('quiet-reason')).not.toBeInTheDocument();
});

test('a running card does not show a reason yet', () => {
  render(AgentRuntimeActivityCard, {
    interaction: { ...base, quiet_reason: { text: 'Not needed here.', at: '2026-09-06T10:01:00Z' } },
  });
  expect(screen.queryByTestId('quiet-reason')).not.toBeInTheDocument();
});

test('a run with a plan shows its progress on the collapsed line; a run without one shows no line', () => {
  const planned = {
    ...base,
    narration_shared: true,
    snapshot: {
      plan_title: 'Ship it',
      plan: [
        { text: 'read the code', status: 'completed' },
        { text: 'running the tests', status: 'in_progress' },
        { text: 'deploy', status: 'pending' },
      ],
    },
  };
  const { unmount } = render(AgentRuntimeActivityCard, { interaction: planned });
  expect(screen.getByTestId('runtime-plan-line')).toHaveTextContent('· 1 of 3 · running the tests');
  unmount();

  render(AgentRuntimeActivityCard, { interaction: { ...base, narration_shared: true, snapshot: {} } });
  expect(screen.queryByTestId('runtime-plan-line')).not.toBeInTheDocument();
});

test('the plan line keeps the last state after the run ends and hides when narration is not shared', () => {
  const finished = {
    ...base,
    active: false,
    status: 'completed',
    status_label: 'finished',
    narration_shared: true,
    snapshot: {
      plan_status: 'completed',
      plan: [
        { text: 'a', status: 'completed' },
        { text: 'b', status: 'completed' },
      ],
    },
  };
  const { unmount } = render(AgentRuntimeActivityCard, { interaction: finished });
  expect(screen.getByTestId('runtime-plan-line')).toHaveTextContent('2 of 2');
  unmount();

  render(AgentRuntimeActivityCard, { interaction: { ...finished, narration_shared: false } });
  expect(screen.queryByTestId('runtime-plan-line')).not.toBeInTheDocument();
});

test('shows waking status_label without adding wake lifecycle rows to the event list', async () => {
  const waking = {
    ...base,
    status_label: 'is waking up',
    snapshot: { phase: 'waking' },
    events: [
      { id: '1', type: 'wake.started', data: {} },
      { id: '2', type: 'wake.finished', data: {} },
    ],
  };
  const { container, rerender } = render(AgentRuntimeActivityCard, { interaction: waking });
  expect(screen.getByText('is waking up')).toBeInTheDocument();
  await fireEvent.click(container.querySelector('summary'));
  await fireEvent.click(screen.getByRole('button', { name: 'Show commands' }));
  expect(within(screen.getByRole('list', { name: 'Work so far' })).queryAllByRole('listitem')).toHaveLength(0);

  await rerender({ interaction: { ...base, status_label: 'is working', snapshot: {} } });
  expect(screen.getByText('is working')).toBeInTheDocument();
});

test('an arriving, here or settled run shows its creature and phrase beside the name', () => {
  render(AgentRuntimeActivityCard, {
    interaction: {
      ...base,
      agent_name: 'Mira',
      agent_colour: 'violet',
      status_stage: 'here',
      status_creature: 'cat',
      status_phrase: 'is keeping company',
      status_plain: 'is working',
    },
  });
  const creature = screen.getByTestId('status-creature');
  expect(creature).toHaveAttribute('aria-hidden', 'true');
  expect(creature).toHaveAttribute('data-family', 'cat');
  expect(creature).toHaveAttribute('data-stage', 'here');
  expect(creature.className).toContain('text-violet-600');
  expect(screen.getByTestId('runtime-status-text')).toHaveTextContent('is keeping company');
  expect(screen.queryByText(/is working/, { selector: 'summary *' })).not.toBeInTheDocument();
  const announcement = screen.getByTestId('runtime-stage-announcement');
  expect(announcement).toHaveTextContent('Mira is working');
  expect(announcement).toHaveAttribute('aria-live', 'polite');
  expect(announcement.closest('summary')).toBeNull();
});

test('a run with no stage keeps its plain words and no creature', () => {
  render(AgentRuntimeActivityCard, {
    interaction: { ...base, active: false, status: 'failed', status_label: 'finished with an error', status_stage: null },
  });
  expect(screen.queryByTestId('status-creature')).not.toBeInTheDocument();
  expect(screen.getByTestId('runtime-status-text')).toHaveTextContent('finished with an error');
  expect(screen.getByTestId('runtime-stage-announcement')).toHaveTextContent('');
});

test('the announcement changes with the stage, and the creature stays the same family', async () => {
  const arriving = {
    ...base,
    agent_name: 'Reed',
    status_stage: 'arriving',
    status_creature: 'bat',
    status_phrase: 'is tuning in',
    status_plain: 'is waking up',
  };
  const { rerender } = render(AgentRuntimeActivityCard, { interaction: arriving });
  expect(screen.getByTestId('runtime-stage-announcement')).toHaveTextContent('Reed is waking up');
  await rerender({
    interaction: { ...arriving, status_stage: 'here', status_phrase: 'is leaning in', status_plain: 'is working' },
  });
  expect(screen.getByTestId('runtime-stage-announcement')).toHaveTextContent('Reed is working');
  expect(screen.getByTestId('status-creature')).toHaveAttribute('data-family', 'bat');
  expect(screen.getByTestId('status-creature')).toHaveAttribute('data-stage', 'here');
  expect(screen.getByTestId('runtime-status-text')).toHaveTextContent('is leaning in');
});

test('a live creature falls back to plain words when reports go quiet on the card clock', async () => {
  vi.useFakeTimers({ toFake: ['setInterval', 'clearInterval', 'performance', 'Date'] });
  vi.setSystemTime(new Date('2030-01-01T00:00:00Z')); // Deliberately unlike the server clock.
  try {
    const interaction = {
      ...base,
      agent_name: 'Mira',
      started_at: '2026-10-12T10:00:00Z',
      server_time: '2026-10-12T10:01:00Z',
      last_report_at: '2026-10-12T10:01:00Z',
      reporter_health: 'live',
      status_stage: 'here',
      status_creature: 'wisp',
      status_phrase: 'is keeping company',
      status_plain: 'is working',
    };
    const { unmount } = render(AgentRuntimeActivityCard, { interaction });
    expect(screen.getByTestId('status-creature')).toBeInTheDocument();
    expect(screen.getByTestId('runtime-status-text')).toHaveTextContent('is keeping company');
    await vi.advanceTimersByTimeAsync(35000);
    await tick();
    expect(screen.getByText(/Live updates interrupted/)).toBeInTheDocument();
    expect(screen.queryByTestId('status-creature')).not.toBeInTheDocument();
    expect(screen.getByTestId('runtime-status-text')).toHaveTextContent('is working');
    expect(screen.getByTestId('runtime-stage-announcement')).toHaveTextContent('');
    unmount();
  } finally {
    vi.useRealTimers();
  }
});

test('a finished run with deferred events fetches them once, when its card is opened', async () => {
  const fetchMock = vi.fn(async () => ({
    ok: true,
    json: async () => ({ runtime_interaction: { events: withCommands.events } }),
  }));
  vi.stubGlobal('fetch', fetchMock);
  try {
    const interaction = {
      ...withCommands,
      id: 'run-a',
      conversation_id: 'chatX',
      revision: 1000001,
      active: false,
      status: 'completed',
      status_label: 'finished',
      snapshot: { narration_capability: 'supported' },
      events: undefined,
      events_deferred: true,
    };
    const { container } = render(AgentRuntimeActivityCard, { interaction, accountId: 'acct1' });
    await tick();
    expect(fetchMock).not.toHaveBeenCalled();

    const details = container.querySelector('details');
    details.open = true;
    await fireEvent(details, new Event('toggle'));
    await tick();
    expect(fetchMock).toHaveBeenCalledTimes(1);
    expect(fetchMock.mock.calls[0][0]).toBe('/accounts/acct1/chats/chatX/activity?interaction=run-a');
    await vi.waitFor(() => expect(screen.getByText('First I checked the tests.')).toBeInTheDocument());
    expect(screen.queryByText('No shared working narration received.')).not.toBeInTheDocument();
    expect(fetchMock).toHaveBeenCalledTimes(1);
  } finally {
    vi.unstubAllGlobals();
  }
});

test('a failed deferred read is retried when the card is opened again', async () => {
  const fetchMock = vi
    .fn()
    .mockResolvedValueOnce({ ok: false, status: 500 })
    .mockResolvedValueOnce({ ok: true, json: async () => ({ runtime_interaction: { events: withCommands.events } }) });
  vi.stubGlobal('fetch', fetchMock);
  try {
    const interaction = {
      ...withCommands, id: 'run-b', conversation_id: 'chatX', revision: 1000001, active: false,
      status: 'completed', status_label: 'finished', snapshot: {}, events: undefined, events_deferred: true,
    };
    const { container } = render(AgentRuntimeActivityCard, { interaction, accountId: 'acct1' });
    const details = container.querySelector('details');
    details.open = true;
    await fireEvent(details, new Event('toggle'));
    await vi.waitFor(() => expect(screen.getByText("This run's activity couldn't be loaded.")).toBeInTheDocument());
    details.open = false;
    await fireEvent(details, new Event('toggle'));
    details.open = true;
    await fireEvent(details, new Event('toggle'));
    await vi.waitFor(() => expect(screen.getByText('First I checked the tests.')).toBeInTheDocument());
    expect(fetchMock).toHaveBeenCalledTimes(2);
  } finally {
    vi.unstubAllGlobals();
  }
});
