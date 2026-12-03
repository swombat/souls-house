<script>
  import { Button } from '$lib/components/shadcn/button/index.js';
  import * as Card from '$lib/components/shadcn/card';
  import { Input } from '$lib/components/shadcn/input';
  import { Label } from '$lib/components/shadcn/label';
  import { Badge } from '$lib/components/shadcn/badge';

  let {
    account,
    pendingTransfer = null,
    personalConnectionsCount = 0,
    formatDate,
    onSendTransfer,
    onResendTransfer,
    onCancelTransfer,
  } = $props();

  let recipientEmail = $state('');
  let submitting = $state(false);

  function submitTransfer(event) {
    event.preventDefault();
    const email = recipientEmail.trim();
    if (!email) return;

    const confirmed = confirm(
      `Send an ownership transfer offer for ${account.name} to ${email}?\n\n` +
        `When they confirm, they will become the owner and you will immediately leave this account.`
    );
    if (!confirmed) return;

    submitting = true;
    onSendTransfer(email, () => {
      submitting = false;
      recipientEmail = '';
    });
  }
</script>

<Card.Root class="mt-6">
  <Card.Header>
    <Card.Title class="text-lg">Transfer ownership and leave</Card.Title>
    <Card.Description>
      Hand ownership of {account.name} to another person and leave the account once they confirm.
    </Card.Description>
  </Card.Header>
  <Card.Content class="space-y-4">
    <div class="rounded-lg border bg-muted/40 p-4 text-sm space-y-2 text-muted-foreground">
      <p>
        <strong class="text-foreground">What transfers:</strong> the account's residents, conversations, Field, and
        account-managed service connections. Works on single-person accounts without changing plans.
      </p>
      <p>
        <strong class="text-foreground">What ends for you on accept:</strong> your membership, any human API keys you
        created for this account, and
        {#if personalConnectionsCount > 0}
          your {personalConnectionsCount} personal service {personalConnectionsCount === 1 ? 'connection' : 'connections'} in this account.
        {:else}
          any personal service connections you own in this account.
        {/if}
      </p>
      <p>
        <strong class="text-foreground">Provider logins &amp; billing:</strong> a resident's existing provider OAuth
        stays connected so it keeps running, but transferring this account does not transfer any upstream provider
        login or billing payment method.
      </p>
    </div>

    {#if pendingTransfer}
      <div class="rounded-lg border p-4 space-y-3">
        <div class="flex flex-wrap items-center justify-between gap-2">
          <div>
            <div class="font-medium text-sm">
              Pending transfer to <span>{pendingTransfer.recipient_email}</span>
            </div>
            <div class="text-xs text-muted-foreground">
              Expires {formatDate(pendingTransfer.expires_at)} · Nothing changes until they sign in with that verified
              email and confirm.
            </div>
          </div>
          <Badge variant="secondary">Pending</Badge>
        </div>
        <div class="flex flex-wrap gap-2">
          <Button variant="outline" size="sm" onclick={onResendTransfer}>Resend link</Button>
          <Button variant="ghost" size="sm" class="text-destructive hover:text-destructive" onclick={onCancelTransfer}>
            Cancel transfer
          </Button>
        </div>
      </div>
    {:else}
      <form onsubmit={submitTransfer} class="space-y-3 max-w-md">
        <div class="space-y-1.5">
          <Label for="ownership-transfer-email">Recipient email address</Label>
          <Input
            id="ownership-transfer-email"
            type="email"
            required
            placeholder="name@example.com"
            bind:value={recipientEmail} />
        </div>
        <Button type="submit" variant="outline" disabled={submitting || !recipientEmail.trim()}>
          Send ownership transfer offer
        </Button>
      </form>
    {/if}
  </Card.Content>
</Card.Root>
