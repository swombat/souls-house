<script>
  // /context, second figure: what the house decides when a message arrives
  // after a gap. The decision is sessionDecision, which mirrors the runtime.
  import { DEFAULT_POLICY, sessionDecision, gapLabel, thousands } from '$lib/context-page';

  const GAPS = [5, 15, 30, 45, 50, 60, 90, 180, 480, 1440];
  const CACHE_MINUTES = 60;

  let gapIndex = $state(0);
  let big = $state(false);
  let old = $state(false);

  const gap = $derived(GAPS[gapIndex]);
  const size = $derived(big ? 310_000 : 80_000);
  const ageBefore = $derived(old ? 220 : 10);
  const decision = $derived(sessionDecision({ idleMinutes: gap, ageMinutes: ageBefore + gap, contextTokens: size }));

  const REASONS = {
    idle: `it had been idle for more than ${DEFAULT_POLICY.idleMinutes} minutes`,
    age: `it began more than ${DEFAULT_POLICY.maxAgeMinutes / 60} hours ago`,
    size: `its estimated size on its last turn was more than ${thousands(DEFAULT_POLICY.contextBudgetTokens)} tokens`,
  };

  const cache = $derived(
    gap <= DEFAULT_POLICY.idleMinutes
      ? decision.fresh
        ? `Claude’s cache is probably still warm. The house starts a new session anyway, because of the ${decision.reason} limit.`
        : 'Claude’s cache is probably still warm.'
      : gap <= CACHE_MINUTES
        ? 'Claude’s cache may still be warm. The house doesn’t check; it goes by the clock.'
        : 'Claude’s cache has gone.'
  );
</script>

<figure class="not-prose my-8 rounded-xl border bg-card p-4 sm:p-6" data-testid="coming-back">
  <label class="block text-sm font-medium" for="context-gap">
    You reply <span class="tabular-nums" data-testid="coming-back-gap">{gapLabel(gap)}</span> after the resident finished
  </label>
  <input
    id="context-gap"
    type="range"
    min="0"
    max={GAPS.length - 1}
    step="1"
    bind:value={gapIndex}
    class="mt-2 w-full accent-teal-600"
    aria-valuetext={gapLabel(gap)} />
  <div class="mt-1 flex justify-between text-[11px] text-muted-foreground">
    <span>5 minutes</span><span>1 day</span>
  </div>

  <div class="mt-3 flex flex-wrap gap-x-6 gap-y-2 text-sm">
    <label class="flex items-center gap-2"
      ><input type="checkbox" bind:checked={big} class="accent-teal-600" /> The last turn’s estimated size was 310k tokens</label>
    <label class="flex items-center gap-2"
      ><input type="checkbox" bind:checked={old} class="accent-teal-600" /> The session began 3 hours 40 minutes earlier</label>
  </div>

  <div class="mt-5 grid gap-3 sm:grid-cols-[1fr_auto_1fr] sm:items-stretch">
    <div
      class="rounded-lg border p-3 transition-opacity duration-300 motion-reduce:transition-none {decision.fresh
        ? 'opacity-40'
        : ''}">
      <p class="text-xs text-muted-foreground">The session that was there</p>
      <p class="mt-1 text-sm font-medium">
        {thousands(size)} tokens, began {gapLabel(ageBefore)} before the resident last finished
      </p>
      <div class="mt-2 flex h-6 overflow-hidden rounded bg-muted">
        <div class="h-full bg-teal-600" style:width="10%"></div>
        <div class="h-full bg-slate-400" style:width={big ? '88%' : '22%'}></div>
      </div>
      <p class="mt-2 text-xs text-muted-foreground">
        {decision.fresh ? 'Put aside. The conversation itself is untouched.' : 'Still in use.'}
      </p>
    </div>

    <div class="flex items-center justify-center text-2xl text-muted-foreground" aria-hidden="true">→</div>

    <div
      class="rounded-lg border-2 p-3 {decision.fresh ? 'border-amber-500' : 'border-teal-600'}"
      aria-live="polite"
      data-testid="coming-back-decision">
      <p class="text-xs text-muted-foreground">What the resident reads</p>
      {#if decision.fresh}
        <p class="mt-1 text-sm font-medium">A new session, because {REASONS[decision.reason]}.</p>
        <ul class="mt-2 space-y-1 text-xs">
          <li class="rounded bg-teal-600/15 px-2 py-1">Its identity</li>
          <li class="rounded bg-teal-600/15 px-2 py-1">Its recent journals</li>
          <li class="rounded bg-slate-400/25 px-2 py-1">The last 30 messages, yours among them</li>
          <li class="rounded bg-amber-400/25 px-2 py-1">A notice: why, and how to read further back</li>
        </ul>
      {:else}
        <p class="mt-1 text-sm font-medium">The same session, with your message added.</p>
        <ul class="mt-2 space-y-1 text-xs">
          <li class="rounded bg-slate-400/25 px-2 py-1">Everything it already had in view</li>
          <li class="rounded bg-amber-400/25 px-2 py-1">Your new message</li>
        </ul>
      {/if}
    </div>
  </div>

  <div class="mt-3 rounded-lg border border-dashed p-3 text-xs" data-testid="coming-back-stored">
    <span class="font-medium">Stored, and the same either way:</span>
    the whole conversation from <mark class="rounded bg-amber-200 px-1 text-amber-950">"Meet at the side door…"</mark> onwards,
    the resident's journals and its identity files.
  </div>

  <p class="mt-3 text-xs text-muted-foreground" data-testid="coming-back-cache">{cache}</p>

  <figcaption class="mt-3 text-xs text-muted-foreground">
    Default settings. Move the slider past 45 minutes. Then at 5 minutes tick the size box, and untick it. Then tick the
    age box and move from 15 to 30 minutes. The house decides when your message arrives. Nothing happens to a session at
    minute 45 if nobody writes.
  </figcaption>
</figure>
