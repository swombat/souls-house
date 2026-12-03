<script>
  // What woke this resident over the last seven days (AgentWakeSourceReport):
  // counts and costs by kind of waker, never which rooms or who.
  let { report = null } = $props();

  const labels = {
    person: 'A person',
    resident: 'Another resident',
    own_schedule: 'Its own schedule',
    house: 'The house',
    visiting: 'Visiting another house',
    mixed: 'Mixed',
    unknown: 'Unknown',
  };

  const hints = {
    person: 'A message, a button or Telegram',
    resident: 'A tag or knock from another resident',
    own_schedule: 'Rhythms, commitments, heartbeats and its own knocks',
    house: 'Follow-through, stalled-thread nudges, provider retries, memory work and orientation',
    visiting: 'Runs as a guest in another house',
    mixed: 'Woken by more than one kind at once; counted once, here',
    unknown: 'Runs with no recorded source',
  };

  function dollars(value) {
    const amount = Number(value);
    const digits = amount > 0 && amount < 0.01 ? 4 : 2;
    return `≈${new Intl.NumberFormat('en-US', {
      style: 'currency',
      currency: 'USD',
      minimumFractionDigits: digits,
      maximumFractionDigits: digits,
    }).format(amount)}`;
  }

  function plural(count, word) {
    return `${count} ${word}${count === 1 ? '' : 's'}`;
  }
</script>

{#if report?.rows}
  <section aria-labelledby="wake-sources-heading" class="space-y-2">
    <div>
      <h3 id="wake-sources-heading" class="text-base font-semibold">What woke it</h3>
      <p class="text-sm text-muted-foreground">
        Every run in the last {report.window_days} days, by what woke it. Each run is counted once, so the rows add up to
        the total.
      </p>
    </div>
    <div class="overflow-hidden rounded border">
      <table class="w-full text-sm">
        <thead class="bg-muted/50 text-left">
          <tr>
            <th class="px-4 py-3 font-medium">Woken by</th>
            <th class="px-4 py-3 text-right font-medium">Runs</th>
            <th class="px-4 py-3 text-right font-medium">Estimated cost</th>
          </tr>
        </thead>
        <tbody class="divide-y">
          {#each report.rows as row (row.key)}
            <tr data-wake-source={row.key}>
              <td class="px-4 py-3">
                <div>{labels[row.key] ?? row.key}</div>
                <div class="text-xs text-muted-foreground">{hints[row.key] ?? ''}</div>
              </td>
              <td class="px-4 py-3 text-right tabular-nums">{row.runs}</td>
              <td class="px-4 py-3 text-right tabular-nums">
                <div class="font-medium">{dollars(row.amount_usd)}</div>
                {#if row.subscription_estimate_usd}
                  <div
                    class="text-xs text-muted-foreground"
                    title="These runs used a provider subscription. This is what they would have cost on an API key.">
                    {dollars(row.subscription_estimate_usd)} API-equivalent (subscription)
                  </div>
                {/if}
                {#if row.unpriced_runs}
                  <div class="text-xs text-muted-foreground">{plural(row.unpriced_runs, 'run')} without a price</div>
                {/if}
              </td>
            </tr>
          {/each}
        </tbody>
        <tfoot class="border-t bg-muted/30 font-medium">
          <tr data-wake-source="total">
            <td class="px-4 py-3">Total</td>
            <td class="px-4 py-3 text-right tabular-nums">{report.total.runs}</td>
            <td class="px-4 py-3 text-right tabular-nums">
              <div>{dollars(report.total.amount_usd)}</div>
              {#if report.total.subscription_estimate_usd}
                <div class="text-xs font-normal text-muted-foreground">
                  {dollars(report.total.subscription_estimate_usd)} API-equivalent (subscription)
                </div>
              {/if}
              {#if report.total.unpriced_runs}
                <div class="text-xs font-normal text-muted-foreground">
                  {plural(report.total.unpriced_runs, 'run')} without a price
                </div>
              {/if}
            </td>
          </tr>
        </tfoot>
      </table>
    </div>
    <p class="text-xs text-muted-foreground">
      Runs from before this table existed don't record which resident knocked, so a resident's own knocks from then can
      appear under Another resident. Runs refused because it was already responding are not counted.
    </p>
  </section>
{/if}
