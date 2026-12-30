<script>
  import { Desktop, FolderSimple, GoogleChromeLogo, Terminal, WarningCircle } from 'phosphor-svelte';
  import { Switch } from '$lib/components/shadcn/switch';
  import { Label } from '$lib/components/shadcn/label/index.js';
  import ResidentFolders from '$lib/components/accounts/ResidentFolders.svelte';

  // What one resident may do on one computer: a switch per power, then its
  // folders. The page decides what a change does (turning a power on asks
  // first); this only says which switch or folder was touched.
  let { device, resident, platform = null, manages = false, busy = false, redraw = 0, onpower, onfolder } = $props();
</script>

<section class="rounded-xl border bg-card" data-testid="computer-resident">
  <div class="flex items-center gap-3 border-b px-4 py-3">
    <span
      class="flex size-8 shrink-0 items-center justify-center rounded-full bg-primary/10 text-sm font-semibold text-primary">
      {resident.name.slice(0, 1)}
    </span>
    <p class="min-w-0 flex-1 truncate font-medium">{resident.name}</p>
  </div>
  <div class="divide-y">
    {#if resident.unknown_locally}
      <p class="flex gap-1.5 px-4 py-3 text-xs text-muted-foreground" data-testid="unknown-locally">
        <WarningCircle size={14} class="mt-px shrink-0" />
        <span>
          {#if !device.connected}
            {device.name} is offline and hasn't said what {resident.name} may do there. Reconnect it to check what's available.
          {:else}
            {device.name} hasn't included {resident.name} yet. Residents added after pairing need companion v0.7.5 or later
            there: <a class="underline" href="/companion">update it</a>.
          {/if}
          {#if device.connected}If you've only just added {resident.name}, reload first.{/if}
        </span>
      </p>
    {/if}
    <div class="px-4 py-3">
      <div class="flex items-center justify-between gap-4">
        <Label for="execute-{device.id}-{resident.id}" class="flex min-w-0 items-center gap-2.5 font-normal">
          <Terminal size={18} class="shrink-0 text-muted-foreground" />
          <span>Run commands</span>
        </Label>
        <Switch
          id="execute-{device.id}-{resident.id}"
          checked={resident.execute}
          disabled={!manages || busy || (resident.unknown_locally && !resident.execute)}
          onCheckedChange={(value) => onpower('execute', value)} />
      </div>
      {#if resident.execute && !resident.unknown_locally && (resident.commands_off_locally ?? device.commands_off_locally)}
        <p class="mt-2 flex gap-1.5 text-xs text-muted-foreground" data-testid="commands-off-locally">
          <WarningCircle size={14} class="mt-px shrink-0" />
          {#if platform === 'mac'}
            {#if device.commands_off_locally === false && resident.commands_off_locally}
              This Mac still refuses commands for {resident.name}. To allow everyone on the Mac's list, choose “Allow
              commands for everyone here…” in its companion menu. If that isn't there, update the companion, or turn
              “Let residents run commands on this Mac” off and on again.
            {:else}
              This Mac hasn't allowed commands yet. Turn on “Let residents run commands on this Mac” in its menu bar.
            {/if}
          {:else if platform === 'linux'}
            {#if device.commands_off_locally === false && resident.commands_off_locally}
              Commands are on for other residents here, but not for {resident.name}. Update that resident with
              <code class="font-mono">souls-house-companion policy apply</code>
              (<code class="font-mono">commands on --all</code> would allow every resident).
            {:else}
              This computer hasn't allowed commands yet. Run <code class="font-mono"
                >souls-house-companion commands on</code> there (or use the tray icon).
            {/if}
          {:else}
            This computer hasn't allowed commands yet. Allow commands in the companion on that computer.
          {/if}
        </p>
      {/if}
    </div>
    <div class="px-4 py-3">
      <div class="flex items-center justify-between gap-4">
        <Label for="desktop-{device.id}-{resident.id}" class="flex min-w-0 items-center gap-2.5 font-normal">
          <Desktop size={18} class="shrink-0 text-muted-foreground" />
          <span>Use apps (desktop)</span>
        </Label>
        <Switch
          id="desktop-{device.id}-{resident.id}"
          checked={resident.desktop}
          disabled={!manages || busy}
          onCheckedChange={(value) => onpower('desktop', value)} />
      </div>
      {#if resident.desktop}
        <p class="mt-2 flex gap-1.5 text-xs text-muted-foreground">
          <WarningCircle size={14} class="mt-px shrink-0" />
          Also needs the switch in the menu bar on that computer, and only reaches the apps listed there.
        </p>
      {/if}
    </div>
    {#if platform !== 'windows'}
      <div class="px-4 py-3">
        <div class="flex items-center justify-between gap-4">
          <Label for="browser-{device.id}-{resident.id}" class="flex min-w-0 items-center gap-2.5 font-normal">
            <GoogleChromeLogo size={18} class="shrink-0 text-muted-foreground" />
            <span>Use Chrome</span>
          </Label>
          <Switch
            id="browser-{device.id}-{resident.id}"
            checked={resident.browser}
            disabled={!manages || busy}
            onCheckedChange={(value) => onpower('browser', value)} />
        </div>
        {#if resident.browser}
          <p class="mt-2 flex gap-1.5 text-xs text-muted-foreground">
            <WarningCircle size={14} class="mt-px shrink-0" />
            <span>
              Also needs Chrome access switched on in the companion on that computer, and
              <a
                href="https://chromewebstore.google.com/detail/kbefeccjdoigfffocalbjhfeenpgdonf"
                class="underline underline-offset-4"
                target="_blank"
                rel="noopener noreferrer">its extension added to Chrome</a
              >.
            </span>
          </p>
        {/if}
      </div>
    {/if}
    <div class="px-4 py-3">
      <p class="flex items-center gap-2.5 text-sm">
        <FolderSimple size={18} class="shrink-0 text-muted-foreground" />
        Folders
      </p>
      <ResidentFolders {device} {resident} can_manage={manages} {busy} {redraw} onchoose={onfolder} />
    </div>
  </div>
</section>
