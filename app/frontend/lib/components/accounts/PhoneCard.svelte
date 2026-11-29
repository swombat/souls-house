<script>
  // A phone that registered itself from the mobile app (eVwpdj). It
  // starts with nothing on: no resident can ask it for anything until its
  // owner chooses one, one conversation and one action at a time.
  import { DeviceMobile } from 'phosphor-svelte';
  import { Button } from '$lib/components/shadcn/button/index.js';
  import DeviceControls from '$lib/components/accounts/DeviceControls.svelte';

  let { device, state: deviceState, manages = false, busy = false, onsend, onremove } = $props();

  const statusLabel = { online: 'Online', paused: 'Paused', offline: 'Offline' };
  let phone = $derived(device.phone);
  let grants = $derived(phone.grants ?? []);
  let choices = $derived(phone.grant_choices ?? []);
  let adding = $state(false);
  let chosenChatId = $state('');
  let chosenResidentId = $state('');

  let chosenChat = $derived(choices.find((c) => c.id === chosenChatId) ?? null);
  let availableResidents = $derived(chosenChat ? chosenChat.residents : []);
  let chosenResident = $derived(availableResidents.find((r) => r.id === chosenResidentId) ?? null);

  function pickChat(id) {
    chosenChatId = id;
    chosenResidentId = '';
  }

  function allowGrant() {
    if (!chosenChat || !chosenResident) return;
    onsend({
      control: 'phone_grant',
      grant_action: 'add',
      action_name: 'photo',
      chat_id: chosenChat.id,
      resident_id: chosenResident.id,
    });
    adding = false;
    chosenChatId = '';
    chosenResidentId = '';
  }

  function revokeGrant(grant) {
    if (grant.revoke_handle) {
      onsend({
        control: 'phone_grant',
        grant_action: 'remove',
        revoke_handle: grant.revoke_handle,
      });
      return;
    }
    onsend({
      control: 'phone_grant',
      grant_action: 'remove',
      action_name: grant.action,
      chat_id: grant.chat_id,
      resident_id: grant.resident_id,
    });
  }
</script>

<article class="overflow-hidden rounded-2xl border bg-card shadow-sm" data-testid="phone" data-status={deviceState}>
  <div class="p-4 sm:px-5">
    <div class="flex items-start gap-3 sm:gap-4">
      <div
        class="relative flex size-12 shrink-0 items-center justify-center rounded-xl bg-gradient-to-br from-slate-800 to-slate-950 text-white shadow-inner">
        <DeviceMobile size={24} />
        <span class="absolute -bottom-0.5 -right-0.5 flex size-3.5 items-center justify-center rounded-full bg-card">
          <span
            class={`size-2.5 rounded-full ${
              deviceState === 'online' ? 'bg-emerald-500' : deviceState === 'paused' ? 'bg-amber-500' : 'bg-zinc-400'
            }`}></span>
        </span>
      </div>
      <div class="min-w-0 flex-1">
        <div class="flex flex-wrap items-center gap-x-2 gap-y-1">
          <h3 class="truncate font-semibold leading-snug">{device.name}</h3>
          <span
            data-testid="computer-status"
            class={`rounded-full px-2 py-0.5 text-xs font-medium ${
              deviceState === 'online'
                ? 'bg-emerald-100 text-emerald-800 dark:bg-emerald-950 dark:text-emerald-200'
                : deviceState === 'paused'
                  ? 'bg-amber-100 text-amber-900 dark:bg-amber-950 dark:text-amber-200'
                  : 'bg-muted text-muted-foreground'
            }`}>
            {statusLabel[deviceState]}
          </span>
        </div>
        <p class="mt-1 text-sm text-muted-foreground" data-testid="phone-owner">Owner: {phone.owner_name}</p>
        {#if grants.length === 0}
          <p class="mt-1 text-sm" data-testid="phone-access">No resident can ask this phone for photos yet.</p>
        {:else}
          <ul class="mt-2 space-y-1.5" data-testid="phone-grants">
            {#each grants as grant, index (grant.revoke_handle ?? `${grant.resident_id}:${grant.action}:${grant.chat_id}:${index}`)}
              <li class="flex flex-wrap items-center justify-between gap-2 rounded-lg border bg-muted/30 px-3 py-1.5 text-sm">
                {#if grant.opaque}
                  <span>{grant.label}</span>
                {:else}
                  <span>
                    <strong>{grant.resident_name}</strong> can ask for a photo in <strong>{grant.chat_title}</strong>
                  </span>
                {/if}
                {#if manages}
                  <Button size="sm" variant="ghost" disabled={busy} onclick={() => revokeGrant(grant)}>Turn off</Button>
                {/if}
              </li>
            {/each}
          </ul>
        {/if}
      </div>
    </div>
  </div>

  {#if phone.owned_by_you && choices.length > 0}
    <div class="border-t px-4 py-3 sm:px-5" data-testid="phone-grant-consent">
      {#if !adding}
        <div class="flex flex-wrap items-center justify-between gap-2">
          <p class="text-sm font-medium">Let a resident ask you for photos?</p>
          <Button size="sm" variant="outline" disabled={busy} onclick={() => (adding = true)}>
            Choose resident and conversation
          </Button>
        </div>
      {:else}
        <p class="text-sm font-medium">Let a resident ask you for photos?</p>
        <div class="mt-2 grid gap-2 sm:grid-cols-2">
          <select
            class="rounded-md border bg-background px-2.5 py-1.5 text-sm"
            aria-label="Conversation"
            value={chosenChatId}
            onchange={(e) => pickChat(e.currentTarget.value)}>
            <option value="">Choose a conversation…</option>
            {#each choices as chat (chat.id)}
              <option value={chat.id}>{chat.title}{chat.private ? ' (private)' : ''}</option>
            {/each}
          </select>
          <select
            class="rounded-md border bg-background px-2.5 py-1.5 text-sm"
            aria-label="Resident"
            disabled={!chosenChat}
            value={chosenResidentId}
            onchange={(e) => (chosenResidentId = e.currentTarget.value)}>
            <option value="">Choose a resident…</option>
            {#each availableResidents as resident (resident.id)}
              <option value={resident.id}>{resident.name}</option>
            {/each}
          </select>
        </div>
        {#if chosenChat && chosenResident}
          <p class="mt-2 text-xs text-muted-foreground" data-testid="phone-consent-copy">
            {chosenResident.name} can ask for a photo in <strong>{chosenChat.title}</strong> when this app is open.
            You decide each time whether to take and send one. {chosenResident.name} can’t open your camera. You can
            turn requests off in Devices.
          </p>
        {/if}
        <div class="mt-3 flex flex-wrap gap-2">
          <Button size="sm" disabled={busy || !chosenChat || !chosenResident} onclick={allowGrant}>
            Allow photo requests
          </Button>
          <Button size="sm" variant="ghost" disabled={busy} onclick={() => ((adding = false), (chosenChatId = ''), (chosenResidentId = ''))}>
            Not now
          </Button>
        </div>
      {/if}
    </div>
  {/if}

  {#if manages}
    <div class="border-t bg-muted/20 px-4 pb-5 pt-4 sm:px-5">
      <DeviceControls
        {device}
        state={deviceState}
        {busy}
        offline="The app isn't open on this phone right now."
        online="The app is open."
        {onsend}
        {onremove} />
    </div>
  {/if}
</article>
