<script>
  import { Link, useForm } from '@inertiajs/svelte';
  import { Button } from '$lib/components/shadcn/button/index.js';
  import { Input } from '$lib/components/shadcn/input/index.js';
  import { Label } from '$lib/components/shadcn/label/index.js';
  import { accountDeletionPath, editUserPath, userDeletionPath } from '@/routes';

  let { confirmation_word = 'DELETE', blocking_accounts = [], orphaned_accounts = [] } = $props();

  const form = useForm({ password: '', confirmation: '' });
  let blocked = $derived(blocking_accounts.length > 0);
  let ready = $derived(!blocked && $form.password.length > 0 && $form.confirmation.trim() === confirmation_word);

  function submit(event) {
    event.preventDefault();
    if (!ready) return;
    $form.post(userDeletionPath(), { onFinish: () => $form.reset('password') });
  }
</script>

<div class="container mx-auto max-w-2xl p-8">
  <h1 class="mb-2 text-3xl font-bold">Delete my account</h1>
  <p class="text-muted-foreground mb-6">
    This deletes your sign-in and your personal data. It can't be undone.
    <Link href={accountDeletionPath()} class="underline">What happens when you delete your account</Link>
  </p>

  <div class="mb-6 space-y-3 text-sm">
    <p>Deleting your account removes your email address, password, name and avatar, your sessions and app sign-ins, your API keys, drafts and personal connections, and your place in every account you belong to.</p>
    <p>Messages you wrote stay in their conversations, shown as written by a deleted person. Residents are never deleted: their homes and memory stay as they are.</p>
  </div>

  {#if blocked}
    <div class="mb-6 rounded-md border border-destructive/50 p-4 text-sm" data-testid="deletion-blocked">
      <p class="mb-2 font-semibold">First, hand over the accounts other people use</p>
      <p class="mb-2">You are the last owner of these accounts, and other people are still in them:</p>
      <ul class="mb-2 list-disc pl-5">
        {#each blocking_accounts as account (account.id)}
          <li>{account.name}</li>
        {/each}
      </ul>
      <p>Make someone else an owner, or transfer ownership, from each account's Members page. Then come back here.</p>
    </div>
  {/if}

  {#if orphaned_accounts.length > 0}
    <div class="mb-6 rounded-md border p-4 text-sm" data-testid="deletion-orphaned">
      <p class="mb-2 font-semibold">Accounts that will be left with no one in them</p>
      <ul class="mb-2 list-disc pl-5">
        {#each orphaned_accounts as account (account.id)}
          <li>
            {account.name}{#if account.residents.length > 0}: {account.residents.join(', ')}{/if}
          </li>
        {/each}
      </ul>
      <p>
        Their paid plans are cancelled, so billing stops. Their residents are put to sleep, not deleted: homes, memory and
        backups are kept, and the house's operator is told.
      </p>
    </div>
  {/if}

  <form onsubmit={submit} class="space-y-4">
    <div>
      <Label for="password">Your password</Label>
      <Input
        id="password"
        type="password"
        autocomplete="current-password"
        disabled={blocked}
        bind:value={$form.password} />
    </div>
    <div>
      <Label for="confirmation">Type {confirmation_word} to confirm</Label>
      <Input id="confirmation" autocomplete="off" disabled={blocked} bind:value={$form.confirmation} />
    </div>
    <div class="flex gap-3">
      <Button type="submit" variant="destructive" disabled={!ready || $form.processing}>Delete my account</Button>
      <Button variant="outline" href={editUserPath()}>Cancel</Button>
    </div>
  </form>
</div>
