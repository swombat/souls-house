<script>
  import { page, router } from '@inertiajs/svelte';
  import { Button } from '$lib/components/shadcn/button/index.js';
  import * as Card from '$lib/components/shadcn/card';
  import FlashMessages from '$lib/components/FlashMessages.svelte';
  import { loginPath, logoutPath } from '@/routes';

  let {
    token,
    status = 'invalid',
    transfer = null,
    signed_in = false,
    signed_in_email = null,
    signed_in_confirmed = false,
    email_matches = false,
    can_accept = false,
  } = $props();

  let accepting = $state(false);

  function acceptTransfer() {
    accepting = true;
    router.post(
      `/ownership-transfers/${token}/accept`,
      {},
      {
        onFinish: () => {
          accepting = false;
        },
      }
    );
  }

  function signOut() {
    router.delete(logoutPath());
  }
</script>

<svelte:head>
  <title>Ownership Transfer · souls.house</title>
</svelte:head>

<div class="mx-auto max-w-xl px-4 py-12 space-y-6">
  <FlashMessages flash={$page.props.flash} />

  <Card.Root>
    <Card.Header>
      <Card.Title>Account ownership transfer</Card.Title>
      {#if transfer}
        <Card.Description>
          {transfer.sender_name} ({transfer.sender_email}) offered ownership of <strong>{transfer.account_name}</strong>.
        </Card.Description>
      {/if}
    </Card.Header>
    <Card.Content class="space-y-4">
      {#if status === 'invalid'}
        <p class="text-sm text-muted-foreground">This ownership transfer link is invalid.</p>
      {:else if status === 'cancelled'}
        <p class="text-sm text-muted-foreground">
          This ownership transfer has been cancelled or superseded by a newer link.
        </p>
      {:else if status === 'expired'}
        <p class="text-sm text-muted-foreground">
          This ownership transfer link has expired. Ask the account owner to send a new one.
        </p>
      {:else if status === 'accepted'}
        <p class="text-sm text-muted-foreground">This ownership transfer has already been accepted.</p>
      {:else if transfer}
        <div class="rounded-lg border bg-muted/40 p-4 text-sm space-y-2 text-muted-foreground">
          <p>
            <strong class="text-foreground">What happens when you confirm:</strong> you become the confirmed owner of
            <strong class="text-foreground">{transfer.account_name}</strong>, and {transfer.sender_name} immediately
            leaves the account and loses access.
          </p>
          <p>
            <strong class="text-foreground">What you inherit:</strong>
            {transfer.residents_count} {transfer.residents_count === 1 ? 'resident' : 'residents'}, the account's
            conversations and Field, and
            {transfer.account_managed_connections_count} account-managed service
            {transfer.account_managed_connections_count === 1 ? 'connection' : 'connections'}.
            {#if transfer.personal_name_will_update}
              The default personal account name will update to your email address.
            {/if}
          </p>
          <p>
            <strong class="text-foreground">What does not transfer:</strong> the outgoing owner's personal service
            connections and human API keys are revoked. Keeping a resident's existing provider OAuth working does not
            transfer any upstream provider login or billing payment method.
          </p>
        </div>

        {#if !signed_in}
          <p class="text-sm text-muted-foreground">
            Sign in with your verified email address (<strong class="text-foreground">{transfer.recipient_email}</strong>)
            to accept this transfer.
          </p>
          <a href={loginPath()}>
            <Button>Sign in to continue</Button>
          </a>
        {:else if !email_matches}
          <p class="text-sm text-muted-foreground">
            You are signed in as <strong class="text-foreground">{signed_in_email}</strong>, but this transfer was sent
            to <strong class="text-foreground">{transfer.recipient_email}</strong>. Sign out and sign in with that
            account to accept.
          </p>
          <Button variant="outline" onclick={signOut}>Sign out</Button>
        {:else if !signed_in_confirmed}
          <p class="text-sm text-muted-foreground">
            Please confirm your email address ({signed_in_email}) before accepting ownership.
          </p>
        {:else if can_accept}
          <Button onclick={acceptTransfer} disabled={accepting}>
            {accepting ? 'Transferring ownership…' : `Accept ownership of ${transfer.account_name}`}
          </Button>
        {/if}
      {/if}
    </Card.Content>
  </Card.Root>
</div>
