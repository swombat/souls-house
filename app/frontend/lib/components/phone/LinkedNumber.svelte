<script>
  import { router } from '@inertiajs/svelte';
  import { Button } from '$lib/components/shadcn/button/index.js';
  import { Input } from '$lib/components/shadcn/input/index.js';
  import { userPhoneNumberPath } from '@/routes';

  let { entry, available = false, busy = false, onRetry } = $props();

  let label = $state('');
  let renaming = $state(false);

  function rename(event) {
    event.preventDefault();
    router.patch(
      userPhoneNumberPath(entry.id),
      { label },
      { preserveScroll: true, onSuccess: () => (renaming = false) }
    );
  }

  function remove() {
    if (!confirm(`Remove ${entry.number}?`)) return;
    router.delete(userPhoneNumberPath(entry.id), { preserveScroll: true });
  }
</script>

<li class="rounded-md border p-4" data-testid="linked-number">
  <div class="flex flex-wrap items-center justify-between gap-3">
    <div>
      {#if entry.label}<p class="font-medium">{entry.label}</p>{/if}
      <p class={entry.label ? 'text-sm text-muted-foreground' : 'font-medium'}>{entry.number}</p>
    </div>
    <div class="flex flex-wrap gap-2">
      {#if entry.status === 'failed' && available}
        <Button size="sm" disabled={busy} onclick={onRetry}>Ring it again</Button>
      {/if}
      <Button
        size="sm"
        variant="outline"
        onclick={() => {
          label = entry.label ?? '';
          renaming = !renaming;
        }}>Rename</Button>
      <Button size="sm" variant="outline" onclick={remove}>Remove</Button>
    </div>
  </div>

  {#if renaming}
    <form onsubmit={rename} class="mt-3 flex gap-2">
      <Input aria-label="Label" maxlength={60} bind:value={label} />
      <Button type="submit" size="sm">Save</Button>
    </form>
  {/if}

  <div class="mt-2 text-sm" aria-live="polite">
    {#if entry.status === 'verified'}
      <p class="text-muted-foreground">Verified</p>
    {:else if entry.status === 'failed'}
      <p class="text-destructive">Not verified. {entry.failure}</p>
    {:else if entry.code}
      <p>Ringing now. Answer, and type this code on the phone's keypad:</p>
      <p class="my-2 font-mono text-3xl font-bold tracking-widest" data-testid="validation-code">{entry.code}</p>
    {:else}
      <p>Asking Twilio to ring it…</p>
    {/if}
  </div>
</li>
