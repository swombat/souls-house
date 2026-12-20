<script>
  import { page, router } from '@inertiajs/svelte';
  import { Button } from '$lib/components/shadcn/button/index.js';
  import * as Card from '$lib/components/shadcn/card';
  import { editAccountPath } from '@/routes';
  import AccountSettingsLayout from '$lib/components/accounts/AccountSettingsLayout.svelte';
  import PendingInvitationsCard from '$lib/components/accounts/PendingInvitationsCard.svelte';
  import TeamMembersCard from '$lib/components/accounts/TeamMembersCard.svelte';
  import ResidentRolesCard from '$lib/components/accounts/ResidentRolesCard.svelte';
  import OwnershipTransferCard from '$lib/components/accounts/OwnershipTransferCard.svelte';
  import FlashMessages from '$lib/components/FlashMessages.svelte';
  import { createDynamicSync } from '$lib/use-sync';

  let {
    account,
    members = [],
    can_manage = false,
    can_invite_owner = false,
    can_invite_admin = false,
    is_owner = false,
    residents = [],
    can_change_resident_roles = false,
    current_user_id,
    pending_ownership_transfer = null,
    personal_connections_count = 0,
  } = $props();

  const updateSync = createDynamicSync();
  $effect(() => {
    updateSync({
      [`Account:${account.id}`]: [
        'account',
        'members',
        'can_manage',
        'can_invite_owner',
        'can_invite_admin',
        'is_owner',
        'residents',
        'can_change_resident_roles',
        'pending_ownership_transfer',
        'personal_connections_count',
      ],
    });
  });

  let showInviteForm = $state(false);
  let inviteAccount = account.id;
  $effect(() => {
    if (inviteAccount !== account.id) {
      inviteAccount = account.id;
      showInviteForm = false;
    }
  });

  function formatDate(dateString) {
    return new Date(dateString).toLocaleDateString('en-US', {
      year: 'numeric',
      month: 'short',
      day: 'numeric',
    });
  }

  function goToConvertConfirmation() {
    router.visit(editAccountPath(account.id) + '?convert=true');
  }

  function removeMember(member) {
    if (confirm(`Remove ${member.display_name} from ${account.name}?`)) {
      router.delete(`/accounts/${account.id}/members/${member.id}`);
    }
  }

  function changeRole(member, role) {
    if (role === member.role) return;
    router.patch(`/accounts/${account.id}/members/${member.id}`, { role }, { preserveScroll: true });
  }

  function changeResidentRole(resident, role) {
    if (role === resident.role) return;
    router.patch(`/accounts/${account.id}/resident_roles/${resident.id}`, { role }, { preserveScroll: true });
  }

  function resendInvitation(member) {
    router.post(`/accounts/${account.id}/invitations/${member.id}/resend`);
  }

  function handleInvite(event) {
    const { email, role } = event.detail;
    router.post(`/accounts/${account.id}/invitations`, { email, role });
    showInviteForm = false;
  }

  function leaveAccount() {
    const connectionsNote =
      personal_connections_count > 0
        ? ` Your ${personal_connections_count} personal service ${personal_connections_count === 1 ? 'connection' : 'connections'} and human API keys in this account will also be revoked.`
        : ' Any human API keys you created for this account will also be revoked.';
    if (confirm(`Leave ${account.name}? You will lose access immediately.${connectionsNote}`)) {
      router.delete(`/accounts/${account.id}/membership`);
    }
  }

  function sendOwnershipTransfer(email, onFinish) {
    router.post(
      `/accounts/${account.id}/ownership_transfer`,
      { recipient_email: email },
      { onFinish }
    );
  }

  function resendOwnershipTransfer() {
    router.post(`/accounts/${account.id}/ownership_transfer/resend`);
  }

  function cancelOwnershipTransfer() {
    if (confirm('Cancel this pending ownership transfer? The previous link will stop working.')) {
      router.delete(`/accounts/${account.id}/ownership_transfer`);
    }
  }

  const pendingInvitations = $derived(members.filter((m) => m.invitation_pending));
  const activeMembers = $derived(members.filter((m) => !m.invitation_pending));
</script>

<svelte:head>
  <title>Users · {account.name}</title>
</svelte:head>

<AccountSettingsLayout
  {account}
  active="users"
  title="Users"
  description="Manage who belongs to this account and pending invitations.">
  <FlashMessages flash={$page.props.flash} />

  {#if account.personal}
    <Card.Root>
      <Card.Header>
        <Card.Title>Personal account</Card.Title>
        <Card.Description>Only you belong to this account, so nobody else can be invited.</Card.Description>
      </Card.Header>
      <Card.Content class="space-y-4">
        <p class="text-sm text-muted-foreground">
          To invite other people to share this account's residents, keys and settings, convert it to a team account.
        </p>
        <Button onclick={goToConvertConfirmation} variant="outline">Convert to team account</Button>
      </Card.Content>
    </Card.Root>
  {:else}
    <TeamMembersCard
      members={activeMembers}
      canManage={can_manage}
      canInviteOwner={can_invite_owner}
      canInviteAdmin={can_invite_admin}
      currentUserId={current_user_id}
      bind:showInviteForm
      {formatDate}
      onInvite={handleInvite}
      onRemoveMember={removeMember}
      onChangeRole={changeRole}
      onLeaveAccount={leaveAccount} />

    {#if pendingInvitations.length > 0}
      <PendingInvitationsCard
        invitations={pendingInvitations}
        canManage={can_manage}
        {formatDate}
        onResendInvitation={resendInvitation}
        onRemoveMember={removeMember} />
    {/if}

    {#if residents.length > 0}
      <ResidentRolesCard
        {residents}
        canChangeRoles={can_change_resident_roles}
        onChangeRole={changeResidentRole} />
    {/if}
  {/if}

  {#if is_owner}
    <OwnershipTransferCard
      {account}
      pendingTransfer={pending_ownership_transfer}
      personalConnectionsCount={personal_connections_count}
      {formatDate}
      onSendTransfer={sendOwnershipTransfer}
      onResendTransfer={resendOwnershipTransfer}
      onCancelTransfer={cancelOwnershipTransfer} />
  {/if}
</AccountSettingsLayout>
