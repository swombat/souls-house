<script>
  // A phone that registered itself from the mobile app (eVwpdj). It
  // starts with nothing on: no resident can ask it for anything until its
  // owner allows that resident. Permissions are per action: the owner ticks
  // every resident who may ask, and saves once (Daniel, eVwpdj: not one
  // resident at a time). Each request still names the conversation it comes
  // from, and the photo lands there.
  import { DeviceMobile } from 'phosphor-svelte';
  import { Button } from '$lib/components/shadcn/button/index.js';
  import DeviceControls from '$lib/components/accounts/DeviceControls.svelte';
  import DeviceName from '$lib/components/accounts/DeviceName.svelte';
  import PhoneLocationControls from '$lib/components/accounts/PhoneLocationControls.svelte';
  import { dormantFrom, isDirty, savePayload, tickedFrom } from '$lib/phoneGrants.js';

  let { device, state: deviceState, thisPhone = false, manages = false, busy = false, onsend, onremove } = $props();

  const statusLabel = { online: 'Online', paused: 'Paused', offline: 'Offline' };
  const actionLabel = { photo: 'Take a photo', location: 'Share location' };
  const actionVerb = { photo: 'ask for a photo', location: 'see your location' };

  let phone = $derived(device.phone);
  let grants = $derived(phone.grants ?? []);
  let choices = $derived(phone.grant_choices ?? []);
  let actions = $derived(phone.actions ?? ['photo']);

  const grantedFor = (action) => grants.filter((g) => g.action === action);
  const dormantFor = (action) => dormantFrom(grants, action);

  // The owner's ticks per action, redrawn from the server whenever its
  // grants change (a save here or elsewhere).
  let picked = $state({});
  $effect(() => {
    picked = Object.fromEntries(actions.map((a) => [a, tickedFrom(grants, choices, a)]));
  });

  const isPicked = (action, id) => (picked[action] ?? []).includes(id);
  function toggle(action, id) {
    const current = picked[action] ?? [];
    picked = { ...picked, [action]: current.includes(id) ? current.filter((x) => x !== id) : [...current, id] };
  }
  const allPicked = (action) => choices.length > 0 && choices.every((r) => isPicked(action, r.id));
  function selectAll(action) {
    picked = { ...picked, [action]: allPicked(action) ? [] : choices.map((r) => r.id) };
  }
  const dirty = (action) => isDirty(grants, choices, action, picked[action] ?? []);

  function save(action) {
    onsend({
      control: 'phone_grant',
      grant_action: 'set',
      action_name: action,
      resident_ids: savePayload(picked[action] ?? [], choices),
      grant_revision: phone.grant_revision,
    });
  }

  function revokeGrant(grant) {
    onsend({
      control: 'phone_grant',
      grant_action: 'remove',
      action_name: grant.action,
      resident_id: grant.resident_id,
    });
  }

  const names = (list) =>
    list.length <= 1 ? (list[0] ?? '') : `${list.slice(0, -1).join(', ')} and ${list[list.length - 1]}`;
</script>

<article
  class="group/device overflow-hidden rounded-2xl border bg-card shadow-sm"
  data-testid="phone"
  data-status={deviceState}>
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
          <DeviceName {device} {manages} {busy} {onsend} />
          {#if thisPhone}
            <span
              data-testid="this-phone"
              class="rounded-full bg-primary/10 px-2 py-0.5 text-xs font-medium text-primary">This phone</span>
          {/if}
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
      </div>
    </div>
  </div>

  {#if phone.owned_by_you && phone.retired_grants > 0}
    <p class="border-t px-4 py-3 text-sm text-muted-foreground sm:px-5" data-testid="phone-retired-grants">
      Photo permission is now given to a resident for every conversation you share, not one conversation at a time.
      {phone.retired_grants === 1 ? 'Your earlier permission' : 'Your earlier permissions'} for a single conversation
      {phone.retired_grants === 1 ? 'was' : 'were'} turned off. Allow a resident again if you want them to ask.
    </p>
  {/if}

  {#snippet dormantList(list)}
    <ul class="mt-2 space-y-1.5" data-testid="phone-dormant-grants">
      {#each list as grant (`${grant.resident_id}:${grant.action}`)}
        <li
          class="flex flex-wrap items-center justify-between gap-2 rounded-lg border border-dashed px-3 py-1.5 text-sm">
          <span class="text-muted-foreground"
            ><strong>{grant.resident_name}</strong> isn't active now. Their permission stays until you turn it off.</span>
          <Button size="sm" variant="ghost" disabled={busy} onclick={() => revokeGrant(grant)}>Turn off</Button>
        </li>
      {/each}
    </ul>
  {/snippet}

  {#each actions as action (action)}
    {@const granted = grantedFor(action).filter((g) => !g.dormant)}
    <section class="border-t px-4 py-3 sm:px-5" data-testid={`phone-action-${action}`}>
      <div class="flex flex-wrap items-baseline justify-between gap-2">
        <h4 class="text-sm font-medium">{actionLabel[action] ?? action}</h4>
        <p class="text-xs text-muted-foreground" data-testid="phone-access">
          {granted.length === 0
            ? action === 'location'
              ? 'No resident can see your location yet'
              : 'No resident can ask yet'
            : `${names(granted.map((g) => g.resident_name))} can ${actionVerb[action] ?? 'ask'}`}
        </p>
      </div>

      {#if phone.owned_by_you && choices.length > 0}
        <div class="mt-2 rounded-lg border" data-testid="phone-grant-consent">
          <ul class="divide-y">
            {#each choices as resident (resident.id)}
              <li>
                <label class="flex cursor-pointer items-center gap-3 px-3 py-2.5 text-sm">
                  <input
                    type="checkbox"
                    class="size-4 accent-primary"
                    checked={isPicked(action, resident.id)}
                    disabled={busy}
                    onchange={() => toggle(action, resident.id)} />
                  <span class="min-w-0 flex-1 truncate">{resident.name}</span>
                </label>
              </li>
            {/each}
          </ul>
          <div class="flex flex-wrap items-center justify-between gap-2 border-t bg-muted/20 px-3 py-2">
            <Button size="sm" variant="ghost" disabled={busy} onclick={() => selectAll(action)}>
              {allPicked(action) ? 'Clear all' : 'Select all current residents'}
            </Button>
            <Button size="sm" disabled={busy || !dirty(action)} onclick={() => save(action)}>Save</Button>
          </div>
        </div>
        <p class="mt-2 text-xs text-muted-foreground" data-testid="phone-consent-copy">
          {#if action === 'location'}
            Allowed residents only see your latest position while you're actively sharing — no trail is stored, and
            updates don't wake residents. Stopping sharing clears your stored position immediately. Residents who join
            later aren't included until you tick them.
          {:else}
            A ticked resident can {actionVerb[action] ?? 'ask'} from any conversation they're in with you, while this app
            is open. You decide each time whether to take and send one, and the photo goes to the conversation that asked.
            No resident can open your camera. Residents who join later aren't included until you tick them.
          {/if}
        </p>
        {#if dormantFor(action).length > 0}
          {@render dormantList(dormantFor(action))}
        {/if}
      {:else if phone.owned_by_you && dormantFor(action).length > 0}
        {@render dormantList(dormantFor(action))}
      {:else if grantedFor(action).length > 0}
        <ul class="mt-2 space-y-1.5" data-testid="phone-grants">
          {#each grantedFor(action) as grant (`${grant.resident_id}:${grant.action}`)}
            <li
              class="flex flex-wrap items-center justify-between gap-2 rounded-lg border bg-muted/30 px-3 py-1.5 text-sm">
              <span><strong>{grant.resident_name}</strong> can {actionVerb[action] ?? 'ask'}</span>
              {#if manages}
                <Button size="sm" variant="ghost" disabled={busy} onclick={() => revokeGrant(grant)}>Turn off</Button>
              {/if}
            </li>
          {/each}
        </ul>
      {/if}

      {#if action === 'location'}
        {@const shareAudience = phone.location_share?.recipient_ids
          ? granted.filter((g) => phone.location_share.recipient_ids.includes(g.resident_id))
          : granted}
        <PhoneLocationControls
          share={phone.location_share}
          grantedNames={names(shareAudience.map((g) => g.resident_name))}
          hasGranted={granted.length > 0}
          {thisPhone}
          ownedByYou={phone.owned_by_you}
          {manages}
          {busy}
          {onsend} />
      {/if}
    </section>
  {/each}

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
