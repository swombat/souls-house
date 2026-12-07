<script>
  import { Warning, WindowsLogo } from 'phosphor-svelte';
  import { buttonVariants } from '$lib/components/shadcn/button/index.js';

  // Unsigned, per-user, read-only Windows installers (jXDqyj). SmartScreen is
  // named plainly; the checksum verifies download integrity only and is never
  // framed as a reason to dismiss SmartScreen.
  let { items = [] } = $props();

  const hasArm64 = $derived(items.some((item) => item.key === 'arm64'));
</script>

<div
  class="max-w-xl rounded-xl border border-amber-300 bg-amber-50 p-4 text-left text-sm dark:border-amber-800 dark:bg-amber-950/40"
  data-testid="companion-windows">
  <p class="flex items-center gap-2 font-medium">
    <WindowsLogo size={16} weight="fill" /> Windows, early build (unsigned)
  </p>
  <p class="mt-1 text-muted-foreground">
    Per-user installer (no administrator rights needed). Read-only files only: residents can read, list, and search the
    folders you grant — no writes, no running commands, and no desktop control. After install, the companion window
    opens so you can pick a folder and pair; the system tray icon reopens that window to pause, resume, or disconnect.
  </p>
  <p class="mt-1 text-muted-foreground">
    The Windows build is early: it has run on one Windows 11 computer (x64) so far{hasArm64
      ? '; the ARM64 installer is built but untested'
      : ''}.
  </p>
  <ul class="mt-2 list-disc space-y-1 pl-5 text-muted-foreground">
    <li>
      <span class="inline-flex items-center gap-1 font-medium text-foreground">
        <Warning size={14} class="shrink-0" /> SmartScreen warning:
      </span>
      this installer is not code-signed yet, so Windows Defender SmartScreen may warn (“Windows protected your PC”) or block
      it when you open it.
    </li>
    <li>
      The SHA-256 checksum below lets you check that your download arrived intact (for example with
      <code class="font-mono text-xs">Get-FileHash</code> in PowerShell); it checks the file against the release, not the
      publisher, and is not a reason to dismiss SmartScreen.
    </li>
  </ul>
  {#if items.length > 1}
    <p class="mt-2 text-xs text-muted-foreground">
      Not sure which one? Open <strong>Settings → System → About → System type</strong> on your PC (x64-based processor
      or ARM-based processor).
    </p>
  {/if}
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
