<script>
  import { router } from '@inertiajs/svelte';
  import { Button } from '$lib/components/shadcn/button/index.js';
  import { userPhoneCallPath } from '@/routes';

  let { entry } = $props();

  const statuses = {
    requested: 'Asking Twilio',
    queued: 'Waiting to ring',
    initiated: 'Waiting to ring',
    ringing: 'Ringing',
    'in-progress': 'Answered, playing the message',
    completed: 'Answered',
    busy: 'Busy signal',
    failed: "Couldn't be connected",
    'no-answer': 'Not answered',
    canceled: 'Cancelled',
    refused: 'Refused by Twilio',
    unknown: "Twilio didn't answer, so the phone may or may not have rung",
  };

  const answers = [
    ['mine', 'My number'],
    ['other', 'Another number'],
    ['hidden', 'No number'],
    ['unsure', "Don't know"],
    ['silent', "It didn't ring"],
  ];

  // A busy signal comes back the same whether the phone was engaged or a
  // network turned the call away, so the page says only what it saw: no poll
  // saw ringing, and Twilio timed the end within seconds of the asking.
  const STRAIGHT_AWAY = 5;
  const spanish = (number) => number?.startsWith('+34');
  const busy = $derived(entry.status === 'busy');
  const status = $derived(
    busy && !entry.saw_ringing && entry.ended_after !== null && entry.ended_after <= STRAIGHT_AWAY
      ? 'We got a busy signal straight away, before we saw any sign of ringing'
      : (statuses[entry.status] ?? entry.status)
  );

  const rang = $derived(['completed', 'busy', 'no-answer'].includes(entry.status));
  const details = $derived(
    [
      entry.duration !== null && `${entry.duration} seconds`,
      entry.sip_response_code && `network code ${entry.sip_response_code}`,
      entry.error_code && `Twilio error ${entry.error_code}`,
      entry.error_message,
    ].filter(Boolean)
  );

  function answer(displayed) {
    router.patch(userPhoneCallPath(entry.id), { displayed }, { preserveScroll: true });
  }
</script>

<li class="rounded-md border p-4 text-sm" data-testid="test-call">
  <p class="font-medium">{entry.from} to {entry.to}</p>
  <p class="text-muted-foreground">{new Date(entry.created_at).toLocaleString()}</p>
  <p class="mt-1" aria-live="polite">
    {status}{details.length ? ` · ${details.join(' · ')}` : ''}
  </p>
  {#if busy}
    <p class="mt-2 text-muted-foreground" data-testid="busy-note">
      A busy signal doesn't say who sent it. The phone may have been on another call, or a network may have refused the
      call before it rang.
      {#if spanish(entry.from) && spanish(entry.to)}
        Spanish operators are required to block calls from abroad that show a Spanish number, and these calls are placed
        from outside Spain, so if the phone didn't ring, that is the likely reason.
      {/if}
    </p>
  {/if}
  {#if rang}
    <p class="mt-3">What did the other phone show?</p>
    <div class="mt-2 flex flex-wrap gap-2">
      {#each answers as [value, text] (value)}
        <Button
          size="sm"
          variant={entry.displayed === value ? 'default' : 'outline'}
          aria-pressed={entry.displayed === value}
          onclick={() => answer(value)}>{text}</Button>
      {/each}
    </div>
  {/if}
</li>
