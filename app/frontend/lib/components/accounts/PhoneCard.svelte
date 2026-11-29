<script>
  // A phone that registered itself from the souls.house app (eVwpdj). It
  // starts with nothing on: no resident can ask it for anything until its
  // owner chooses one, one conversation and one action at a time.
  import { DeviceMobile } from 'phosphor-svelte';
  import DeviceControls from '$lib/components/accounts/DeviceControls.svelte';

  let { device, state: deviceState, manages = false, busy = false, onsend, onremove } = $props();

  const statusLabel = { online: 'Online', paused: 'Paused', offline: 'Offline' };
  let phone = $derived(device.phone);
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
        <p class="mt-1 text-sm" data-testid="phone-access">No resident can ask this phone for anything yet.</p>
      </div>
    </div>
  </div>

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
