<script>
  // A phone that registered itself from the mobile app (eVwpdj). It
  // starts with nothing on: no resident can ask it for anything until its
  // owner allows that resident. Each request still names the conversation
  // it comes from, and the photo lands there.
  import { DeviceMobile } from 'phosphor-svelte';
  import { Button } from '$lib/components/shadcn/button/index.js';
  import * as Select from '$lib/components/shadcn/select/index.js';
  import DeviceControls from '$lib/components/accounts/DeviceControls.svelte';

  let { device, state: deviceState, manages = false, busy = false, onsend, onremove } = $props();

  const statusLabel = { online: 'Online', paused: 'Paused', offline: 'Offline' };
  let phone = $derived(device.phone);
  let grants = $derived(phone.grants ?? []);
  let choices = $derived(phone.grant_choices ?? []);
  let chosenResidentId = $state('');
  let chosenResident = $derived(choices.find((r) => r.id === chosenResidentId) ?? null);

  function allowGrant() {
    if (!chosenResident) return;
    onsend({
      control: 'phone_grant',
      grant_action: 'add',
      action_name: 'photo',
      resident_id: chosenResident.id,
    });
    chosenResidentId = '';
  }

  function revokeGrant(grant) {
    onsend({
      control: 'phone_grant',
      grant_action: 'remove',
      action_name: grant.action,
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
            {#each grants as grant (`${grant.resident_id}:${grant.action}`)}
              <li class="flex flex-wrap items-center justify-between gap-2 rounded-lg border bg-muted/30 px-3 py-1.5 text-sm">
                <span><strong>{grant.resident_name}</strong> can ask for a photo</span>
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
      {#if phone.retired_grants > 0}
        <p class="mb-2 text-sm text-muted-foreground" data-testid="phone-retired-grants">
          Photo permission is now given to a resident for every conversation you share, not one conversation at a time.
          {phone.retired_grants === 1 ? 'Your earlier permission' : 'Your earlier permissions'} for a single conversation
          {phone.retired_grants === 1 ? 'was' : 'were'} turned off. Allow a resident again if you want them to ask.
        </p>
      {/if}
      <p class="text-sm font-medium">Let a resident ask you for photos?</p>
      <div class="mt-2 flex min-w-0 flex-wrap items-center gap-2">
        <Select.Root type="single" value={chosenResidentId} onValueChange={(value) => (chosenResidentId = value)}>
          <Select.Trigger class="h-9 w-full min-w-0 sm:w-64" aria-label="Resident">
            <span class="truncate">{chosenResident ? chosenResident.name : 'Choose a resident…'}</span>
          </Select.Trigger>
          <Select.Content>
            {#each choices as resident (resident.id)}
              <Select.Item value={resident.id} label={resident.name}>{resident.name}</Select.Item>
            {/each}
          </Select.Content>
        </Select.Root>
        <Button size="sm" disabled={busy || !chosenResident} onclick={allowGrant}>Allow from any conversation</Button>
      </div>
      {#if chosenResident}
        <p class="mt-2 text-xs text-muted-foreground" data-testid="phone-consent-copy">
          {chosenResident.name} can ask for a photo from any conversation they're in with you, while this app is open.
          You decide each time whether to take and send one, and the photo goes to the conversation that asked.
          {chosenResident.name} can’t open your camera. You can turn requests off here.
        </p>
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
