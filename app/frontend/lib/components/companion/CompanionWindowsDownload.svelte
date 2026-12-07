<script>
  import { Warning, WindowsLogo } from 'phosphor-svelte';
  import { buttonVariants } from '$lib/components/shadcn/button/index.js';

  // Unsigned, per-user, read-only Windows installers (jXDqyj). SmartScreen is
  // named plainly; the checksum verifies download integrity only and is never
  // framed as a reason to dismiss SmartScreen.
  let { items = [] } = $props();
</script>

<div
  class="max-w-xl rounded-xl border border-amber-300 bg-amber-50 p-4 text-left text-sm dark:border-amber-800 dark:bg-amber-950/40"
  data-testid="companion-windows">
  <p class="flex items-center gap-2 font-medium">
    <WindowsLogo size={16} weight="fill" /> Windows, early build (unsigned)
  </p>
  <p class="mt-1 text-muted-foreground">
    Per-user installer (no administrator rights needed). Read-only files only: residents can read, list, and search the
    folders you grant — no writes, no running commands, and no desktop control. Pairs through the setup wizard and runs
    in your system tray to pause, resume, or disconnect.
  </p>
  <ul class="mt-2 list-disc space-y-1 pl-5 text-muted-foreground">
    <li>
      <span class="inline-flex items-center gap-1 font-medium text-foreground">
        <Warning size={14} class="shrink-0" /> SmartScreen warning:
      </span>
      this installer is not code-signed yet, so Windows Defender SmartScreen will show “Windows protected your PC” when you
      open it. Only choose More info → Run anyway if you fetched the installer from this page and are comfortable running
      an unsigned build.
    </li>
    <li>
      The SHA-256 checksum below lets you check that your download arrived intact (for example with
      <code class="font-mono text-xs">Get-FileHash</code> in PowerShell); it checks the file against the release, not the
      publisher, and is not a reason to dismiss SmartScreen.
    </li>
  </ul>
  <div class="mt-3 space-y-3">
    {#each items as item (item.key)}
      <div>
        <a
          href={item.url}
          class={buttonVariants({ variant: 'secondary', size: 'sm' })}
          data-testid="companion-download-windows-{item.key}">
          <WindowsLogo size={16} weight="fill" />
          {item.label}
        </a>
        <p class="mt-1 text-xs break-all text-muted-foreground">
          sha256 <code class="font-mono" data-testid="companion-windows-{item.key}-sha256">{item.sha}</code>
        </p>
      </div>
    {/each}
  </div>
</div>
