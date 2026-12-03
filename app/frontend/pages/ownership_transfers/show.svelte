<script>
  import { onMount } from 'svelte';
  import { page, router } from '@inertiajs/svelte';
  import { Button } from '$lib/components/shadcn/button/index.js';
  import * as Card from '$lib/components/shadcn/card';
  import { Input } from '$lib/components/shadcn/input/index.js';
  import { Label } from '$lib/components/shadcn/label/index.js';
  import FlashMessages from '$lib/components/FlashMessages.svelte';
  import { loginPath, logoutPath } from '@/routes';

  let {
    offer_id = null,
    offer_version = null,
    status = 'missing',
    transfer = null,
    signed_in = false,
    signed_in_email = null,
    signed_in_confirmed = false,
    email_matches = false,
    recipient_has_login = false,
    allow_signups = true,
    password_min_length = 8,
    password_max_length = 72,
    can_accept = false,
  } = $props();

  function extractFragmentToken() {
    if (typeof window === 'undefined') return null;
    const hash = window.location.hash.replace(/^#/, '');
    if (!hash) return null;
    return new URLSearchParams(hash).get('token')?.trim() || null;
  }

  let opening = $state(Boolean(extractFragmentToken()));
  let accepting = $state(false);
  let settingUp = $state(false);
  let firstName = $state('');
  let lastName = $state('');
  let password = $state('');
  let passwordConfirmation = $state('');

  onMount(() => {
    const fragmentToken = extractFragmentToken();
    if (!fragmentToken) {
      opening = false;
      return;
    }

    // Strip the fragment before posting so the token leaves the URL bar immediately
    // and is never transmitted in any HTTP GET request or proxy access log.
    window.history.replaceState(null, '', window.location.pathname);
    opening = true;
    router.post(
      '/ownership-transfers/open',
      { token: fragmentToken },
      {
        replace: true,
        onFinish: () => {
          opening = false;
        },
      }
    );
  });

  function acceptTransfer() {
    accepting = true;
    router.post(
      '/ownership-transfers/accept',
      { offer_id, offer_version },
      {
        onFinish: () => {
          accepting = false;
        },
      }
    );
  }

  function setupRecipient(event) {
    event.preventDefault();
    settingUp = true;
    router.post(
      '/ownership-transfers/setup',
      {
        offer_id,
        offer_version,
        first_name: firstName,
        last_name: lastName,
        password,
        password_confirmation: passwordConfirmation,
      },
      {
        onFinish: () => {
          settingUp = false;
        },
      }
    );
  }

  function confirmEmailFromLink() {
    settingUp = true;
    router.post(
      '/ownership-transfers/setup',
      { offer_id, offer_version },
      {
        onFinish: () => {
          settingUp = false;
        },
      }
    );
  }

  function signOut() {
    router.delete(logoutPath());
  }
</script>

<svelte:head>
  <title>Ownership Transfer</title>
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
      {#if opening}
        <p class="text-sm text-muted-foreground">Opening ownership transfer…</p>
      {:else if status === 'missing'}
        <p class="text-sm text-muted-foreground">
          Open the ownership transfer link from your email to review and accept this transfer.
        </p>
      {:else if status === 'invalid'}
        <p class="text-sm text-muted-foreground">This ownership transfer link is invalid or has expired.</p>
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
          {#if recipient_has_login}
            <p class="text-sm text-muted-foreground">
              Sign in with your verified email address (<strong class="text-foreground">{transfer.recipient_email}</strong>)
              to accept this transfer.
            </p>
            <a href={loginPath()}>
              <Button>Sign in to continue</Button>
            </a>
          {:else if allow_signups}
            <div class="space-y-4">
              <p class="text-sm text-muted-foreground">
                Create your login for <strong class="text-foreground">{transfer.recipient_email}</strong> to review and
                accept this transfer. Opening or completing this step will not create an extra account.
              </p>
              <form onsubmit={setupRecipient} class="space-y-3">
                <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
                  <div class="space-y-1">
                    <Label for="transfer-first-name">First name</Label>
                    <Input id="transfer-first-name" type="text" bind:value={firstName} autocomplete="given-name" required />
                  </div>
                  <div class="space-y-1">
                    <Label for="transfer-last-name">Last name</Label>
                    <Input id="transfer-last-name" type="text" bind:value={lastName} autocomplete="family-name" required />
                  </div>
                </div>
                <div class="space-y-1">
                  <Label for="transfer-password">Password</Label>
                  <Input
                    id="transfer-password"
                    type="password"
                    bind:value={password}
                    minlength={password_min_length}
                    maxlength={password_max_length}
                    autocomplete="new-password"
                    required
                  />
                </div>
                <div class="space-y-1">
                  <Label for="transfer-password-confirmation">Confirm password</Label>
                  <Input
                    id="transfer-password-confirmation"
                    type="password"
                    bind:value={passwordConfirmation}
                    minlength={password_min_length}
                    maxlength={password_max_length}
                    autocomplete="new-password"
                    required
                  />
                </div>
                <div class="flex flex-wrap items-center gap-3 pt-1">
                  <Button type="submit" disabled={settingUp}>
                    {settingUp ? 'Setting up login…' : 'Create login & continue'}
                  </Button>
                  <a href={loginPath()} class="text-sm text-muted-foreground underline underline-offset-4">
                    Already have a login? Sign in
                  </a>
                </div>
              </form>
            </div>
          {:else}
            <p class="text-sm text-muted-foreground">
              New signups are currently closed on this house, so only an existing verified login for
              <strong class="text-foreground">{transfer.recipient_email}</strong> can accept this transfer.
            </p>
            <a href={loginPath()}>
              <Button variant="outline">Sign in</Button>
            </a>
          {/if}
        {:else if !email_matches}
          <p class="text-sm text-muted-foreground">
            You are signed in as <strong class="text-foreground">{signed_in_email}</strong>, but this transfer was sent
            to <strong class="text-foreground">{transfer.recipient_email}</strong>. Sign out and sign in with that
            account to accept.
          </p>
          <Button variant="outline" onclick={signOut}>Sign out</Button>
        {:else if !signed_in_confirmed}
          <p class="text-sm text-muted-foreground">
            Confirm your email address (<strong class="text-foreground">{signed_in_email}</strong>) using this transfer
            link before accepting ownership.
          </p>
          <Button onclick={confirmEmailFromLink} disabled={settingUp}>
            {settingUp ? 'Confirming…' : 'Confirm email & continue'}
          </Button>
        {:else if can_accept}
          <Button onclick={acceptTransfer} disabled={accepting}>
            {accepting ? 'Transferring ownership…' : `Accept ownership of ${transfer.account_name}`}
          </Button>
        {/if}
      {/if}
    </Card.Content>
  </Card.Root>
</div>
