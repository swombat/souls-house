<script>
  // Site Admin pages only (#1263): resident turns whose outcome is unknown.
  // Each holds its session until an operator proves containment and
  // resolves it; nothing else will.
  let { stuck = null } = $props();

  const since = (iso) => (iso ? new Date(iso).toLocaleString() : 'an unrecorded time');
</script>

{#if stuck?.count}
  <div
    role="alert"
    data-testid="stuck-turns-banner"
    class="border-b border-rose-300 bg-rose-50 px-4 py-2 text-sm text-rose-900 dark:border-rose-900 dark:bg-rose-950 dark:text-rose-100">
    <span>
      {stuck.count === 1 ? '1 resident turn is' : `${stuck.count} resident turns are`} stuck with an unknown outcome, and
      {stuck.count === 1 ? 'its session refuses' : 'their sessions refuse'} new turns until an operator resolves
      {stuck.count === 1 ? 'it' : 'them'}:
      {stuck.turns.map((turn) => `${turn.resident} (since ${since(turn.since)})`).join(', ')}{stuck.count >
      stuck.turns.length
        ? ', …'
        : ''}.
    </span>
    <a class="ml-2 underline" href={stuck.path || '/admin/resident_turns'}>Resident Concurrency</a>
  </div>
{/if}
