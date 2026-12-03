<script>
  import { page, router } from '@inertiajs/svelte';
  import { Button } from '$lib/components/shadcn/button/index.js';
  import * as Card from '$lib/components/shadcn/card';
  import FlashMessages from '$lib/components/FlashMessages.svelte';
  import { newAccountPath, logoutPath } from '@/routes';

  let { can_create_account = false, pending_invitations = [] } = $props();

  function acceptInvitation(invitationId) {
    router.post(`/invitations/${invitationId}/accept`);
  }

  function signOut() {
    router.delete(logoutPath());
  }
</script>

<svelte:head>
  <title>No accounts · souls.house</title>
</svelte:head>

<div class="mx-auto max-w-xl px-4 py-12 space-y-6">
  <FlashMessages flash={$page.props.flash} />

  <Card.Root>
    <Card.Header>
      <Card.Title>You're not in any accounts</Card.Title>
      <Card.Description>
        You are still signed in as {$page.props?.user?.email_address}, with no active account memberships.
      </Card.Description>
    </Card.Header>
    <Card.Content class="space-y-6">
      {#if pending_invitations.length > 0}
        <div class="space-y-3">
          <h2 class="text-sm font-medium">Pending invitations</h2>
          {#each pending_invitations as invitation (invitation.id)}
            <div class="flex items-center justify-between gap-3 rounded-lg border p-3">
              <div class="text-sm">
                <div class="font-medium">{invitation.account_name}</div>
                <div class="text-xs text-muted-foreground">
                  Role: {invitation.role}
                </div>
              </div>
              <Button size="sm" onclick={() => acceptInvitation(invitation.id)}>Accept</Button>
            </div>
          {/each}
        </div>
      {/if}

      <div class="flex flex-wrap gap-3">
        {#if can_create_account}
          <a href={newAccountPath()}>
            <Button>Create an account</Button>
          </a>
        {/if}
        <Button variant="outline" onclick={signOut}>Sign out</Button>
      </div>
    </Card.Content>
  </Card.Root>
</div>
