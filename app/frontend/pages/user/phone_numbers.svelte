<script>
  import { onDestroy } from 'svelte';
  import { Link, router } from '@inertiajs/svelte';
  import { Button } from '$lib/components/shadcn/button/index.js';
  import { Input } from '$lib/components/shadcn/input/index.js';
  import { Label } from '$lib/components/shadcn/label/index.js';
  import LinkedNumber from '$lib/components/phone/LinkedNumber.svelte';
  import TestCall from '$lib/components/phone/TestCall.svelte';
  import { editUserPath, userPhoneCallsPath, userPhoneNumbersPath } from '@/routes';

  // The person's own phone numbers, each verified by a call from Twilio, and
  // test calls that show one of them. While a call is going on the page asks
  // again every few seconds; the server asks Twilio. Neither does once calling
  // is switched off.
  let { available = false, numbers = [], calls = [] } = $props();

  let number = $state('');
  let label = $state('');
  let from = $state('');
  let to = $state('');
  let busy = $state(false);

  const verified = $derived(numbers.filter((entry) => entry.status === 'verified'));
  const chosen = $derived(verified.some((entry) => entry.id === from) ? from : (verified[0]?.id ?? ''));
  // Seen on 23 Dec 2026: a +34 number shown on a call to a +34 phone got a
  // busy signal at once and the phone never rang.
  const spanish = (value) => /^(\+|00)34/.test(value.replace(/[\s().-]/g, ''));
  const blockedInSpain = $derived(spanish(verified.find((entry) => entry.id === chosen)?.number ?? '') && spanish(to));
  const working = $derived(
    available && (numbers.some((entry) => entry.status === 'pending') || calls.some((call) => call.open))
  );

  let timer;
  $effect(() => {
    clearInterval(timer);
    if (working)
      timer = setInterval(() => router.reload({ only: ['available', 'numbers', 'calls'], preserveUrl: true }), 3000);
  });
  onDestroy(() => clearInterval(timer));

  function send(path, data, done) {
    if (busy) return;
    busy = true;
    router.post(path, data, {
      preserveScroll: true,
      onSuccess: (page) => {
        if (!page.props.flash?.alert) done?.();
      },
      onFinish: () => (busy = false),
    });
  }

  function link(event) {
    event.preventDefault();
    send(userPhoneNumbersPath(), { number, label }, () => {
      number = '';
      label = '';
    });
  }

  function call(event) {
    event.preventDefault();
    send(userPhoneCallsPath(), { phone_number_id: chosen, to });
  }
</script>

<svelte:head><title>Phone numbers</title></svelte:head>

<div class="container mx-auto max-w-2xl p-8">
  <Link href={editUserPath()} class="text-sm text-muted-foreground hover:underline">User Settings</Link>
  <h1 class="mb-2 mt-2 text-3xl font-bold">Phone numbers</h1>
  <p class="mb-8 text-muted-foreground">
    Link your own numbers so that calls made for you from this house can show them. Only you can call from a number you
    link. For now there is only the test call below; residents can't make calls yet.
  </p>

  {#if !available}
    <p class="mb-8 rounded-md border p-4 text-sm" data-testid="calling-unavailable">
      Calling isn't available to you on this house at the moment. You can still remove numbers.
    </p>
  {/if}

  {#if numbers.length}
    <ul class="mb-8 space-y-3">
      {#each numbers as entry (entry.id)}
        <LinkedNumber
          {entry}
          {available}
          {busy}
          onRetry={() => send(userPhoneNumbersPath(), { number: entry.number })} />
      {/each}
    </ul>
  {/if}

  {#if available}
    <section class="mb-10 rounded-md border p-6">
      <h2 class="mb-2 text-lg font-semibold">Add a number</h2>
      <p class="mb-4 text-sm text-muted-foreground">
        Twilio, the phone company this house uses, rings the number straight away. A recorded voice, in English, asks
        for the code this page shows; type it on the phone's keypad. Have the phone with you.
      </p>
      <form onsubmit={link} class="space-y-4">
        <div>
          <Label for="number">Number, with its country code</Label>
          <Input id="number" type="tel" autocomplete="tel" placeholder="+34 600 111 222" bind:value={number} />
        </div>
        <div>
          <Label for="label">Label (optional)</Label>
          <Input id="label" maxlength={60} placeholder="Spanish mobile" bind:value={label} />
        </div>
        <Button type="submit" disabled={busy || !number.trim()}>Ring it now</Button>
      </form>
    </section>
  {/if}

  {#if available && verified.length}
    <section class="mb-10 rounded-md border p-6">
      <h2 class="mb-2 text-lg font-semibold">Make a test call</h2>
      <p class="mb-4 text-sm text-muted-foreground">
        Rings a phone and plays a short recorded message in English and Spanish, showing the number you choose. Some
        networks replace or block a number shown this way, so look at what the other phone shows.
      </p>
      <form onsubmit={call} class="space-y-4">
        <div>
          <Label for="from">Show this number</Label>
          <select
            id="from"
            class="h-9 w-full rounded-md border border-input bg-background px-3 text-sm"
            value={chosen}
            onchange={(event) => (from = event.currentTarget.value)}>
            {#each verified as entry (entry.id)}
              <option value={entry.id}>{entry.label ? `${entry.label} (${entry.number})` : entry.number}</option>
            {/each}
          </select>
        </div>
        <div>
          <Label for="to">Ring this number</Label>
          <Input id="to" type="tel" autocomplete="off" placeholder="+34 600 333 444" bind:value={to} />
          {#if blockedInSpain}
            <p class="mt-2 text-sm text-muted-foreground" data-testid="spain-note">
              This call will probably not ring. Spanish operators are required to block calls from abroad that show a
              Spanish number, and these calls are placed from outside Spain. You can still try it.
            </p>
          {/if}
        </div>
        <Button type="submit" disabled={busy || !to.trim()}>Call now</Button>
      </form>
    </section>
  {/if}

  {#if calls.length}
    <section>
      <h2 class="mb-3 text-lg font-semibold">Recent test calls</h2>
      <ul class="space-y-3">
        {#each calls as entry (entry.id)}
          <TestCall {entry} />
        {/each}
      </ul>
    </section>
  {/if}
</div>
