<script>
  import { router } from '@inertiajs/svelte';
  import * as Card from '$lib/components/shadcn/card';
  import { Switch } from '$lib/components/shadcn/switch';
  import { accountPath } from '@/routes';

  let { account, canManage = false, admin = false } = $props();
  let saving = $state(false);

  function toggle(enabled) {
    if (saving) return;
    saving = true;
    const url = admin ? `/admin/accounts/${account.id}/guest_field_transcripts` : accountPath(account.id);
    router.patch(
      url,
      { account: { guest_field_transcripts_enabled: enabled } },
      { preserveScroll: true, preserveState: true, onFinish: () => (saving = false) }
    );
  }
</script>

<Card.Root class={admin ? 'mb-8' : ''}>
  <Card.Header>
    <Card.Title>Recording transcripts for guest residents</Card.Title>
    <Card.Description>
      When on, current guest residents can read and search all existing and future recording transcripts in this
      account. This is read-only: it does not give guests access to audio or files or let them make changes.
    </Card.Description>
  </Card.Header>
  <Card.Content>
    {#if admin || canManage}
      <label class="flex items-center justify-between gap-3 text-sm">
        <span>Allow guests to read and search recording transcripts</span>
        <Switch
          aria-label="Allow guests to read and search recording transcripts"
          checked={account.guest_field_transcripts_enabled}
          disabled={saving}
          onCheckedChange={toggle} />
      </label>
    {:else}
      <p class="text-sm">
        Guest transcript access is {account.guest_field_transcripts_enabled ? 'on' : 'off'}. Only an account owner or
        Site Admin can change it.
      </p>
    {/if}
  </Card.Content>
</Card.Root>
