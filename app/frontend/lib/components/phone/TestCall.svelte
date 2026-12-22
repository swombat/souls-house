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
    busy: 'Busy',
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
  ];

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
    {statuses[entry.status] ?? entry.status}{details.length ? ` · ${details.join(' · ')}` : ''}
  </p>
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
