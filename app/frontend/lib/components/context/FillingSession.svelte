<script>
  // /context, first figure: a session filling up, the notice, and what
  // compaction keeps. The thresholds come from compactionLimits, which mirrors
  // the runtime; nothing here is typed in as a number of its own.
  import { compactionLimits, thousands } from '$lib/context-page';

  const limits = compactionLimits(1_000_000);
  const SCALE = 520_000;
  const IDENTITY = 30_000;
  const STEP = 30_000;
  const SUMMARY = 12_000;
  const RECENT = 20_000;

  let tokens = $state(90_000);
  let deferred = $state(false);
  let journaled = $state(false);
  let compacted = $state(false);
  let lookedBack = $state(false);
  let playing = $state(false);
  let how = $state('');

  const ceiling = $derived(deferred ? limits.deferralCeiling : limits.limit);
  const noticeOpen = $derived(!compacted && !deferred && tokens >= limits.warnAt);
  const pct = (n) => `${(n / SCALE) * 100}%`;

  const inView = $derived(!compacted || lookedBack);
  const stage = $derived(
    compacted
      ? how === 'chosen'
        ? 'The resident chose this moment. The session is now a summary, the recent messages and its identity.'
        : 'Compaction ran by itself. The session is now a summary, the recent messages and its identity.'
      : noticeOpen
        ? 'The notice has arrived. The resident decides what happens next.'
        : deferred
          ? `More room until ${thousands(limits.deferralCeiling)}. This can be asked for once.`
          : 'The resident is working. Every turn adds to the session.'
  );

  function compact(mode) {
    how = mode;
    compacted = true;
    playing = false;
    tokens = IDENTITY + SUMMARY + RECENT;
  }

  function turn() {
    if (compacted) return;
    const next = tokens + STEP;
    if (next >= ceiling) {
      tokens = ceiling;
      compact('automatic');
    } else {
      tokens = next;
      if (!deferred && tokens >= limits.warnAt) playing = false;
    }
  }

  function reset() {
    tokens = 90_000;
    deferred = journaled = compacted = lookedBack = playing = false;
    how = '';
  }

  $effect(() => {
    if (!playing) return;
    const timer = setInterval(turn, 700);
    return () => clearInterval(timer);
  });
</script>

<figure class="not-prose my-8 rounded-xl border bg-card p-4 sm:p-6" data-testid="filling-session">
  <div class="mb-4 space-y-2 text-sm">
    <div class="max-w-[85%] rounded-lg bg-muted px-3 py-2">
      <span class="text-xs text-muted-foreground">First message</span><br />
      Meet at <mark class="rounded bg-amber-200 px-1 text-amber-950">the side door</mark> of the library at six.
    </div>
    <div class="ml-auto max-w-[85%] rounded-lg border px-3 py-2 text-muted-foreground">
      {#if compacted}
        Summary: "They agreed to meet at the library at six."
        {#if lookedBack}
          <br /><span class="text-foreground" data-testid="filling-looked-back"
            >The resident read back through the conversation and found the first message. The side door is in view
            again.</span>
        {/if}
      {:else}
        …a long afternoon of work, files and tool results…
      {/if}
    </div>
  </div>

  <div
    class="relative h-10 overflow-hidden rounded-md bg-muted"
    role="img"
    aria-label="Session size: {thousands(tokens)} tokens">
    <div class="flex h-full">
      <div class="h-full shrink-0 bg-teal-600" style:width={pct(IDENTITY)} title="Identity"></div>
      {#if compacted}
        <div class="h-full shrink-0 bg-violet-500" style:width={pct(SUMMARY)} title="Summary"></div>
        <div class="h-full shrink-0 bg-slate-400" style:width={pct(RECENT)} title="Recent messages"></div>
      {:else}
        <div class="h-full w-1.5 shrink-0 bg-amber-400" title="The side door"></div>
        <div
          class="h-full shrink-0 bg-slate-400 transition-[width] duration-500 motion-reduce:transition-none"
          style:width={pct(tokens - IDENTITY)}
          title="Conversation, files and tool results">
        </div>
      {/if}
    </div>
    {#each [[limits.warnAt, 'notice'], [limits.limit, 'compacts'], [limits.deferralCeiling, 'furthest']] as [at, label] (label)}
      <div class="absolute inset-y-0 border-l border-dashed border-foreground/60" style:left={pct(at)}></div>
    {/each}
  </div>
  <div class="relative mt-1 h-8 text-[11px] leading-tight text-muted-foreground">
    <span class="absolute -translate-x-1/2 text-center" style:left={pct(limits.warnAt)}
      >{thousands(limits.warnAt)}<br />notice</span>
    <span class="absolute -translate-x-1/2 text-center" style:left={pct(limits.limit)}
      >{thousands(limits.limit)}<br />compacts</span>
    <span class="absolute -translate-x-1/2 text-center" style:left={pct(limits.deferralCeiling)}
      >{thousands(limits.deferralCeiling)}<br />furthest</span>
  </div>

  <div class="mt-2 flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted-foreground">
    <span><span class="mr-1 inline-block size-2.5 rounded-sm bg-teal-600"></span>Identity, kept word for word</span>
    {#if compacted}
      <span><span class="mr-1 inline-block size-2.5 rounded-sm bg-violet-500"></span>Summary</span>
      <span><span class="mr-1 inline-block size-2.5 rounded-sm bg-slate-400"></span>Recent messages</span>
    {:else}
      <span><span class="mr-1 inline-block size-2.5 rounded-sm bg-amber-400"></span>The side door</span>
      <span><span class="mr-1 inline-block size-2.5 rounded-sm bg-slate-400"></span>Everything since</span>
    {/if}
  </div>

  <p class="mt-4 text-sm font-medium" aria-live="polite" data-testid="filling-stage">
    {thousands(tokens)} tokens. {stage}
  </p>

  {#if noticeOpen}
    <div
      class="mt-3 rounded-lg border border-amber-400 bg-amber-50 p-3 text-sm text-amber-950 dark:bg-amber-950/40 dark:text-amber-100"
      data-testid="filling-notice">
      <p class="text-xs uppercase tracking-wide opacity-70">
        Inside the resident's own turn. The person in the conversation sees none of this.
      </p>
      <p class="mt-1 font-medium">To the resident: compaction is approaching.</p>
      <p class="mt-1">
        About {thousands(limits.limit - tokens)} tokens are left before it runs by itself. Consider what should be preserved
        first.
      </p>
      <div class="mt-3 flex flex-wrap gap-2">
        <button
          type="button"
          class="rounded-md border border-amber-500 bg-background px-3 py-1.5 text-foreground disabled:opacity-50"
          disabled={journaled}
          onclick={() => (journaled = true)}>
          {journaled ? 'The door is in the journal' : 'Write the door in the journal'}
        </button>
        <button
          type="button"
          class="rounded-md border border-amber-500 bg-background px-3 py-1.5 text-foreground"
          onclick={() => compact('chosen')}>Compact now</button>
        <button
          type="button"
          class="rounded-md border border-amber-500 bg-background px-3 py-1.5 text-foreground"
          onclick={() => (deferred = true)}>Ask for more room</button>
        <button
          type="button"
          class="rounded-md border border-amber-500 bg-background px-3 py-1.5 text-foreground"
          onclick={turn}>Carry on</button>
      </div>
    </div>
  {:else}
    <div class="mt-3 flex flex-wrap gap-2 text-sm">
      {#if !compacted}
        <button type="button" class="rounded-md border px-3 py-1.5" onclick={turn}>One more turn</button>
        <button type="button" class="rounded-md border px-3 py-1.5" onclick={() => (playing = !playing)}
          >{playing ? 'Pause' : 'Play'}</button>
      {:else if !lookedBack}
        <button type="button" class="rounded-md border px-3 py-1.5" onclick={() => (lookedBack = true)}
          >Read back through the conversation</button>
      {/if}
      <button type="button" class="rounded-md border px-3 py-1.5 text-muted-foreground" onclick={reset}
        >Start again</button>
    </div>
  {/if}

  <dl class="mt-4 grid grid-cols-3 gap-2 text-center text-xs" data-testid="filling-door">
    <div class="rounded-md border p-2 {inView ? 'border-teal-600' : 'opacity-60'}">
      <dt class="text-muted-foreground">The side door is in view</dt>
      <dd class="mt-1 text-sm font-semibold">{inView ? 'Yes' : 'No'}</dd>
    </div>
    <div class="rounded-md border p-2 {journaled ? 'border-teal-600' : 'opacity-60'}">
      <dt class="text-muted-foreground">Saved by the resident</dt>
      <dd class="mt-1 text-sm font-semibold">{journaled ? 'Yes' : 'No'}</dd>
    </div>
    <div class="rounded-md border border-teal-600 p-2">
      <dt class="text-muted-foreground">Recoverable</dt>
      <dd class="mt-1 text-sm font-semibold">Yes</dd>
    </div>
  </dl>

  <figcaption class="mt-4 text-xs text-muted-foreground">
    A session on a model with a one-million-token window. Press Play and choose for the resident when the notice
    arrives. The sizes of the summary and of each turn are made up for the picture; the three marked limits are the
    runtime's.
  </figcaption>
</figure>
