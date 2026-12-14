<script>
  import { onMount } from 'svelte';
  import { formatTime } from '$lib/utils';
  import { runtimeContactUncertain, runtimeServerTime, runtimeSilenceLabel } from '$lib/runtime-activity';
  import { runtimePlanLine } from '$lib/runtime-plan';
  import SubagentActivity from './SubagentActivity.svelte';
  import StatusCreature from './StatusCreature.svelte';

  let { interaction, accountId = null } = $props();
  let expanded = $state(false);
  // A finished run's event history is left out of the conversation page
  // (events_deferred) and read here the first time its card is opened.
  let deferredEvents = $state({ key: null, events: null, failed: false });
  const eventsKey = $derived(`${interaction.id}:${interaction.revision}`);
  const events = $derived(
    interaction.events_deferred
      ? deferredEvents.key === eventsKey
        ? deferredEvents.events
        : null
      : interaction.events || []
  );
  const eventsLoading = $derived(Boolean(interaction.events_deferred) && events == null && !deferredEvents.failed);
  let hadNarration = $state(false);
  let wasActive = $state(Boolean(interaction.active));
  const mountedAt = performance.now();
  let tick = $state(mountedAt);
  let legacyNow = $state(Date.now());
  let clock = $state({ serverTime: interaction.server_time, receivedAt: mountedAt });
  const serverTime = $derived(interaction.server_time);
  const now = $derived(interaction.run_id ? runtimeServerTime(clock.serverTime, clock.receivedAt, tick) : legacyNow);
  const isActive = $derived(Boolean(interaction.active));
  const backgroundClass = $derived(
    interaction.agent_colour
      ? `bg-${interaction.agent_colour}-100 dark:bg-${interaction.agent_colour}-900`
      : 'bg-muted/20'
  );
  const snapshot = $derived(interaction.snapshot || {});
  const planLine = $derived(interaction.narration_shared === false ? null : runtimePlanLine(snapshot));
  const operations = $derived(Object.values(snapshot.operations || {}));
  let commandsExpanded = $state(false);
  const narrationReceived = $derived(
    Boolean(snapshot.commentary) ||
      (events || []).some((event) => event.type === 'commentary.completed' && event.data?.text)
  );
  const duration = $derived(
    isActive && interaction.started_at && now != null
      ? Math.max(0, now - new Date(interaction.started_at).getTime())
      : interaction.duration_ms
  );
  const healthStale = $derived(
    isActive &&
      (interaction.run_id
        ? interaction.reporter_health === 'stale' ||
          (interaction.last_report_at && runtimeContactUncertain(interaction, now))
        : interaction.reporter_health === 'stale' ||
          (interaction.last_report_at && now - new Date(interaction.last_report_at).getTime() > 30000))
  );
  const silenceLabel = $derived(runtimeSilenceLabel(interaction, now));
  // Arriving, here and settled get a creature and a phrase; every other state
  // keeps its plain status_label (eKmBwJ).
  // The card's own clock can see reports go quiet before the server projects
  // it; an interrupted run must not keep a creature claiming it is alive.
  const stage = $derived(
    interaction.status_stage && interaction.status_creature && !healthStale ? interaction.status_stage : null
  );
  const statusText = $derived(stage && interaction.status_phrase ? interaction.status_phrase : interaction.status_label);
  const announcement = $derived(
    stage && interaction.status_plain ? `${interaction.agent_name} ${interaction.status_plain}` : ''
  );

  $effect(() => {
    // Only a new server timestamp resets the anchor, not a local rerender.
    const receivedAt = performance.now();
    clock = { serverTime, receivedAt };
    tick = receivedAt;
  });

  $effect(() => {
    if (wasActive && !isActive) expanded = false;
    else if (isActive && narrationReceived && !hadNarration) expanded = true;
    wasActive = isActive;
    hadNarration = narrationReceived;
  });

  $effect(() => {
    if (expanded && interaction.events_deferred && accountId && deferredEvents.key !== eventsKey) loadEvents(eventsKey);
    // A failed read is retried when the card is deliberately opened again.
    else if (!expanded && deferredEvents.failed) deferredEvents = { key: null, events: null, failed: false };
  });

  async function loadEvents(key) {
    deferredEvents = { key, events: null, failed: false };
    try {
      const response = await fetch(
        `/accounts/${accountId}/chats/${interaction.conversation_id}/activity?interaction=${encodeURIComponent(interaction.id)}`,
        { headers: { Accept: 'application/json' } }
      );
      if (!response.ok) throw new Error(`activity ${response.status}`);
      const data = await response.json();
      if (deferredEvents.key === key) deferredEvents = { key, events: data.runtime_interaction?.events || [], failed: false };
    } catch {
      if (deferredEvents.key === key) deferredEvents = { key, events: null, failed: true };
    }
  }

  onMount(() => {
    const timer = setInterval(() => {
      tick = performance.now();
      if (!interaction.run_id) legacyNow = Date.now();
    }, 1000);
    return () => clearInterval(timer);
  });

  function eventLabel(event) {
    if (event.data?.label) return `${event.data.label}${event.data.outcome ? ` · ${event.data.outcome}` : ''}`;
    return {
      'attempt.started': 'Runtime started',
      'turn.started': 'Work started',
      'turn.finished': 'Turn finished; runtime may still be closing',
      fallback: 'Starting a fresh attempt',
      'supervisor.finished': 'Runtime finished',
      warning: 'Activity detail unavailable',
    }[event.type];
  }
</script>

<div class="flex justify-start" data-testid="runtime-activity-card" data-run-id={interaction.run_id || interaction.id}>
  <!-- The one plain announcement per stage change; outside the summary so it
       is not part of the disclosure button's name. -->
  <span class="sr-only" aria-live="polite" data-testid="runtime-stage-announcement">{announcement}</span>
  <details
    bind:open={expanded}
    class="w-fit min-w-0 [overflow-wrap:anywhere] max-w-[90%] md:max-w-[75%] rounded-lg border border-dashed border-muted-foreground/30 {backgroundClass}">
    <summary class="cursor-pointer px-4 py-3 text-sm select-none">
      {#if stage}
        <StatusCreature family={interaction.status_creature} {stage} colour={interaction.agent_colour} />
      {/if}
      <span class="font-medium">{interaction.agent_name}</span>
      <span class="text-muted-foreground" data-testid="runtime-status-text"> {statusText}</span>
      {#if planLine}
        <span class="text-muted-foreground" data-testid="runtime-plan-line"> · {planLine}</span>
      {/if}
      {#if duration != null}
        <span class="text-xs text-muted-foreground"> · {Math.round(duration / 1000)}s</span>
      {/if}
      {#if !isActive && interaction.reply_label}
        <span class="text-xs text-muted-foreground"> · {interaction.reply_label}</span>
      {/if}
      {#if !isActive && interaction.quiet_reason?.text}
        <span class="text-xs text-muted-foreground" data-testid="quiet-reason-hint"> · gave a reason</span>
      {/if}
      {#if !isActive && interaction.hook_warning}
        <span class="text-xs text-yellow-700 dark:text-yellow-400" data-testid="hook-warning-hint">
          · hook warning</span>
      {/if}
      {#if healthStale && !silenceLabel}
        <span class="text-xs text-amber-700 dark:text-amber-400"> · Live updates interrupted</span>
      {/if}
      {#if interaction.narration_shared !== false}
        <SubagentActivity
          agents={snapshot.subagents || []}
          overflow={snapshot.subagents_overflow || 0}
          overflowCapped={snapshot.subagents_overflow_capped || false}
          active={isActive}
          stale={healthStale}
          compact />
      {/if}
      {#if silenceLabel}
        <span class="block mt-1 text-xs text-muted-foreground" role="status">{silenceLabel}</span>
      {/if}
    </summary>
    <div class="border-t px-4 py-3 space-y-3 text-sm">
      <p class="text-xs text-muted-foreground">Runtime activity, not a chat reply. Click the summary to minimise.</p>
      {#if !isActive && interaction.hook_warning}
        <p class="text-xs text-yellow-700 dark:text-yellow-400" data-testid="hook-warning">
          {interaction.hook_warning}
        </p>
      {/if}
      {#if !isActive && interaction.quiet_reason?.text}
        <div data-testid="quiet-reason">
          <p class="text-xs text-muted-foreground">
            Stated reason for not replying ({interaction.agent_name}'s own account, not verified)
          </p>
          <p class="whitespace-pre-wrap">{interaction.quiet_reason.text}</p>
        </div>
      {/if}
      {#if !interaction.run_id}
        <p class="text-xs text-muted-foreground">Live activity is unavailable for this older runtime invocation.</p>
      {:else if interaction.reporter_health === 'connecting' && isActive}
        <p class="text-xs text-muted-foreground">Waiting for runtime activity reports.</p>
      {/if}
      {#if interaction.status === 'outcome_unknown'}
        <p class="text-amber-700 dark:text-amber-400">
          Contact was lost. Execution was not confirmed stopped; check before requesting the same work again.
        </p>
      {/if}
      {#if interaction.narration_shared !== false}
        <SubagentActivity
          agents={snapshot.subagents || []}
          overflow={snapshot.subagents_overflow || 0}
          overflowCapped={snapshot.subagents_overflow_capped || false}
          active={isActive}
          stale={healthStale} />
      {/if}
      <button
        type="button"
        class="text-xs underline underline-offset-4"
        aria-expanded={commandsExpanded}
        onclick={() => (commandsExpanded = !commandsExpanded)}>
        {commandsExpanded ? 'Hide commands' : 'Show commands'}
      </button>
      {#if commandsExpanded && operations.length && isActive}
        <ul class="space-y-1">
          {#each operations as operation}
            <li class="break-words">{operation.label}…</li>
          {/each}
        </ul>
      {/if}
      {#if snapshot.commentary}
        <p class="whitespace-pre-wrap">{snapshot.commentary}</p>
      {:else if interaction.narration_shared === false}
        <p class="text-xs text-muted-foreground">Working narration isn't shared.</p>
      {:else if eventsLoading}
        <p class="text-xs text-muted-foreground" data-testid="runtime-events-loading">Loading activity…</p>
      {:else if interaction.events_deferred && deferredEvents.failed && deferredEvents.key === eventsKey}
        <p class="text-xs text-muted-foreground">This run's activity couldn't be loaded.</p>
      {:else if snapshot.narration_capability === 'unsupported' && !narrationReceived}
        <p class="text-xs text-muted-foreground">Narration isn't available from this provider connection.</p>
      {:else if interaction.run_id && !narrationReceived}
        <p class="text-xs text-muted-foreground">No shared working narration received.</p>
      {/if}
      {#if snapshot.plan?.length}
        <ol class="space-y-1" aria-label={snapshot.plan_title || 'Plan'}>
          {#each snapshot.plan as step}
            <li class:line-through={step.status === 'cancelled'}>
              <span class="text-muted-foreground">{step.status.replace('_', ' ')} · </span>{step.text}
            </li>
          {/each}
        </ol>
      {/if}
      <ol class="space-y-1 text-xs text-muted-foreground" aria-label="Work so far">
        {#each events || [] as event (event.id)}
          {#if event.type === 'commentary.completed' && event.data?.text}
            <li class="whitespace-pre-wrap">{event.data.text}</li>
          {:else if eventLabel(event) && (commandsExpanded || event.type === 'warning')}
            <li class="break-words">{eventLabel(event)}</li>
          {/if}
        {/each}
      </ol>
      {#if interaction.detail_dropped}
        <p class="text-xs text-muted-foreground">Some activity detail was omitted to keep this history bounded.</p>
      {/if}
      {#if interaction.history_truncated}
        <p class="text-xs text-muted-foreground">Showing the most recent 100 stored activity events.</p>
      {/if}
      <p class="text-xs text-muted-foreground">{formatTime(interaction.created_at)}</p>
    </div>
  </details>
</div>
