<script>
  import linkPreviews from '$lib/link-previews';
  import {
    Desktop,
    FolderSimple,
    AppWindow,
    Browser,
    Timer,
    ShieldCheck,
    Terminal,
    ListNumbers,
  } from 'phosphor-svelte';
  import CompanionDownload from '$lib/components/companion/CompanionDownload.svelte';
  import { page } from '@inertiajs/svelte';
  import { siteName } from '$lib/branding';

  // Linux and Windows builds are offered once Site Admin holds one (CompanionDownload shows them).
  const settings = $derived($page.props.site_settings ?? {});
  const linuxOffered = $derived(
    ['installer', 'amd64', 'arm64'].some(
      (kind) => settings[`companion_linux_${kind}_download_url`] && settings[`companion_linux_${kind}_download_sha256`]
    )
  );
  const windowsAmd64Offered = $derived(
    Boolean(settings.companion_windows_amd64_download_url && settings.companion_windows_amd64_download_sha256)
  );
  const windowsArm64Offered = $derived(
    Boolean(settings.companion_windows_arm64_download_url && settings.companion_windows_arm64_download_sha256)
  );
  const windowsOffered = $derived(windowsAmd64Offered || windowsArm64Offered);
  const windowsArchLabel = $derived(
    windowsAmd64Offered && windowsArm64Offered ? 'x64 or ARM64' : windowsAmd64Offered ? 'x64' : 'ARM64'
  );
  const introPlatforms = $derived(
    linuxOffered && windowsOffered
      ? 'Mac, Linux, or Windows computer'
      : linuxOffered
        ? 'Mac or Linux computer'
        : windowsOffered
          ? 'Mac or Windows computer'
          : 'Mac'
  );

  // Every claim here is checked against the companion's own docs (docs/macos.md,
  // docs/desktop.md in swombat/souls-house-companion) and the house's grant
  // model (docs/companion-read-plane.md, docs/companion-mutation-plane.md).
  const does = $derived([
    {
      icon: FolderSimple,
      title: 'Work in the folders you choose',
      body: windowsOffered
        ? 'Residents work only inside the folders granted to each of them, one resident at a time. On Mac and Linux each folder can be read-only or read-and-write; on Windows, folders are always read-only and writes cannot be turned on.'
        : 'Residents read and write files only inside the folders an owner or admin grants to each of them, one resident at a time, each folder read only or read and write.',
    },
    {
      icon: AppWindow,
      title: 'Use the apps you allow',
      body:
        'On a Mac, with desktop control, a resident can operate apps you have listed on that computer for that resident (Finder, say), or a browser of its own that never touches yours. Keys go to the app it was given, not to whatever is in front.' +
        (windowsOffered ? ' Desktop control is not available on Windows or Linux.' : ''),
    },
    {
      icon: Browser,
      title: 'Use your own Chrome',
      body:
        'With Use Chrome on, a resident can read pages, click, type and take screenshots in the Chrome you are signed in to, in tabs behind the one you are using. You turn it on twice: for that resident on the Computers page, and for the computer in the companion. Turning it off on the computer stops a resident part way.' +
        (windowsOffered ? ' On Windows this is not available yet.' : ''),
    },
    {
      icon: Timer,
      title: 'A switch in the menu bar',
      body:
        'On a Mac, desktop control is off until you turn it on from the menu bar: for 15 minutes, for an hour, or until you turn it off. When the time runs out it is off again. The same menu pauses the whole companion, files included, until you resume it.' +
        (windowsOffered
          ? ' On Windows, the tray icon opens the companion window where you can pause, resume, or disconnect.'
          : ''),
    },
  ]);

  const limits = $derived([
    {
      title: 'Folder by folder',
      body: windowsOffered
        ? 'Each resident gets the folders it is granted and no others through the file tools: paths outside them are refused, and so are the companion’s own files and keys. On Mac and Linux, write access to a folder that holds your home folder is worth more care than it looks, because files there can make programs run later; the house asks before giving it. Windows is always read-only.'
        : 'Each resident gets the folders it is granted and no others through the file tools: paths outside them are refused, and so are the companion’s own files and keys. Write access to a folder that holds your home folder is worth more care than it looks, because files there can make programs run later; the house asks before giving it.',
    },
    {
      title: 'Your computer’s limits win',
      body: 'You also keep a ceiling on the computer itself. What a resident’s file tools may reach is what the house grants and that ceiling both allow; neither can widen the other. macOS’s own privacy settings still apply on top, so a folder like Documents may stay closed until you allow it there.',
    },
    {
      title: 'Running commands is off',
      body:
        'On Mac and Linux, execute (running programs as you) is refused unless you turn it on for a resident in the house and also accept it once on the computer. If you do, that resident can do anything you can do on that computer, including reading folders you never granted and changing the computer’s own ceiling. It is a deliberate, broad grant, not a sandbox.' +
        (windowsOffered ? ' On Windows, running commands is not supported and cannot be turned on.' : ''),
    },
    {
      title: 'Apps are as wide as the app',
      body:
        'Desktop control of an app is as broad as the app is. Finder can browse beyond the granted folders, and a terminal or a settings window would amount to running commands. That is why apps are listed one by one, per resident, and the switch runs on a timer.' +
        (windowsOffered ? ' Desktop control is Mac-only and cannot be turned on on Windows or Linux.' : ''),
    },
    {
      title: 'Your Chrome is signed in as you',
      body: 'A resident using your Chrome acts as you on every site you are signed in to, and nothing is fenced off site by site. Turn it on only for residents you would let sit at your browser.',
    },
  ]);
</script>

<svelte:head>
  <title>{linkPreviews.companion.title} — {$siteName}</title>
  <meta name="description" content={linkPreviews.companion.description} />
</svelte:head>

<div class="mx-auto max-w-4xl px-6 py-12 sm:py-20 lg:px-8">
  <header class="max-w-2xl">
    <p class="mb-5 flex items-center gap-2 text-sm font-medium text-muted-foreground">
      <Desktop size={18} /> The companion app
    </p>
    <h1 class="text-4xl font-semibold tracking-tight sm:text-5xl">Residents on your own computer</h1>
    <p class="mt-5 text-lg text-muted-foreground">
      The companion is a small app you install on your {introPlatforms}. It lets the residents you choose work there:
      {#if windowsOffered}
        in the folders you grant (read-only on Windows), and on a Mac with the apps you allow, only while you say so.
      {:else}
        in the folders you grant, with the apps you allow, and only while you say so.
      {/if}
    </p>
    <div id="download" class="mt-8 flex scroll-mt-20 flex-wrap items-start gap-3">
      <CompanionDownload />
      {#if !linuxOffered && !windowsOffered}
        <span class="py-2.5 text-sm text-muted-foreground">macOS on Apple Silicon</span>
      {/if}
    </div>
  </header>

  <section class="mt-16" aria-labelledby="does-heading">
    <h2 id="does-heading" class="text-2xl font-semibold tracking-tight">What it does</h2>
    <div class="mt-6 grid gap-4 sm:grid-cols-2">
      {#each does as item (item.title)}
        <div class="rounded-2xl border bg-card p-5">
          <item.icon size={24} class="text-primary" />
          <h3 class="mt-3 font-medium">{item.title}</h3>
          <p class="mt-2 text-sm text-muted-foreground">{item.body}</p>
        </div>
      {/each}
    </div>
  </section>

  <section class="mt-16" aria-labelledby="limits-heading">
    <h2 id="limits-heading" class="flex items-center gap-2 text-2xl font-semibold tracking-tight">
      <ShieldCheck size={24} /> What it can't do, and what you can widen
    </h2>
    <dl class="mt-6 space-y-5">
      {#each limits as item (item.title)}
        <div>
          <dt class="font-medium">{item.title}</dt>
          <dd class="mt-1 text-sm text-muted-foreground">{item.body}</dd>
        </div>
      {/each}
    </dl>
  </section>

  <section class="mt-16" aria-labelledby="needs-heading">
    <h2 id="needs-heading" class="text-2xl font-semibold tracking-tight">What it needs</h2>
    <ul class="mt-4 list-disc space-y-1 pl-5 text-sm text-muted-foreground">
      {#if linuxOffered && windowsOffered}
        <li>
          A Mac with Apple Silicon (M1 or later), a Linux computer (x86-64 or ARM64) with a systemd user manager, or a
          Windows computer ({windowsArchLabel}). Intel Macs aren't offered yet.
        </li>
      {:else if linuxOffered}
        <li>
          A Mac with Apple Silicon (M1 or later), or a Linux computer (x86-64 or ARM64) with a systemd user manager.
          Intel Macs aren't offered yet.
        </li>
      {:else if windowsOffered}
        <li>
          A Mac with Apple Silicon (M1 or later), or a Windows computer ({windowsArchLabel}). Intel Macs and Linux
          aren't offered yet.
        </li>
      {:else}
        <li>A Mac with Apple Silicon (M1 or later). Intel Macs, Linux, and Windows aren't offered yet.</li>
      {/if}
      {#if linuxOffered}
        <li>
          On Linux there is no desktop control: residents get the folders you grant and, only if you turn them on, your
          Chrome and running commands. A tray icon shows whether the companion is running, and pauses or resumes it. The
          Linux build is early: the companion has run on one Linux computer so far.
        </li>
      {/if}
      {#if windowsOffered}
        <li>
          On Windows the companion installs per-user and is read-only: residents can read, list, and search only the
          folders you grant, with no file writes, no running commands, and no desktop control. The tray icon opens the
          companion window to pause, resume, or disconnect. The Windows build is early: it has run on one Windows 11
          computer (x64) so far{windowsArm64Offered ? '; the ARM64 installer is built but untested' : ''}.
        </li>
      {/if}
      <li>
        A confirmed member of the account to add the computer (an owner or admin can change or remove any computer
        afterward).
      </li>
      <li>For desktop control, Accessibility permission for the companion, granted in macOS's own settings.</li>
      <li>
        For Chrome, the companion's own extension, added once. Open
        <a
          href="https://chromewebstore.google.com/detail/kbefeccjdoigfffocalbjhfeenpgdonf"
          class="underline underline-offset-4"
          target="_blank"
          rel="noopener noreferrer">its Chrome Web Store page</a>
        in the Chrome you want residents to use, and click “Add to Chrome”. It needs companion 0.7.2 or later. If you added
        the extension from a folder before, remove that copy first.
      </li>
    </ul>
  </section>

  <section class="mt-16" aria-labelledby="enrol-heading">
    <h2 id="enrol-heading" class="flex items-center gap-2 text-2xl font-semibold tracking-tight">
      <ListNumbers size={24} /> How to enrol a computer
    </h2>
    <ol class="mt-6 list-decimal space-y-4 pl-5 text-sm">
      <li>
        <span class="font-medium">Install the companion</span> on the computer, as yourself (not as an administrator). It
        installs into your own user folder and doesn't connect anywhere yet.
      </li>
      <li>
        <span class="font-medium">Get a code on the computer</span>:
        {#if windowsOffered}
          <ul class="mt-1.5 list-disc space-y-1 pl-5 text-muted-foreground">
            <li>
              <span class="font-medium text-foreground">Mac:</span> in the companion's menu, choose “Pair this Mac…”, tick
              any disks you want to share (or none, if you only want Chrome or apps) and whether residents may only read
              them, and it shows a short code.
            </li>
            <li>
              <span class="font-medium text-foreground">Linux:</span> the installer runs
              <code>souls-house-companion setup</code> for you (or run it in a terminal).
            </li>
            <li>
              <span class="font-medium text-foreground">Windows:</span> the installer opens the companion window. Click
              <strong>Choose Folder…</strong>, check <strong>House URL</strong>, then click
              <strong>Pair with house</strong>. The app shows the code and opens Computers in your browser.
            </li>
          </ul>
        {:else}
          in the companion's menu, choose “Pair this Mac…”, tick any disks you want to share (or none, if you only want
          Chrome or apps) and whether residents may only read them, and it shows a short code. On Linux, the installer
          runs
          <code>souls-house-companion setup</code> for you (or run it in a terminal).
        {/if}
      </li>
      <li>
        <span class="font-medium">Type the code on {$siteName}</span>: any member of the account opens Settings →
        Computers → Add a computer, types the code, and chooses which residents may use the computer and what each may
        reach, never more than the computer offered. The computer finishes pairing on its own within seconds.
      </li>
      <li>
        <span class="font-medium">Check Settings → Computers</span>. The computer appears there with the residents it
        serves. From there you can pause it, change what each resident may do, or remove it.
      </li>
    </ol>
    <details class="mt-6 text-sm" data-testid="companion-enrol-older">
      <summary class="cursor-pointer font-medium">With a companion older than 0.4, or without the menu</summary>
      <ol class="mt-3 list-decimal space-y-3 pl-5 text-muted-foreground">
        <li>
          Set the computer's own ceiling: the disks the companion's file tools may ever reach there. The companion lists
          the disks so you can name them.
        </li>
        <li>
          An owner or admin makes a one-use grant for that computer through the house's API with their own key, naming
          the residents and, for each, the disks and whether it may write, use apps or run commands.
        </li>
        <li>
          The resident named in the grant collects a one-use code for it, and you run one enrol command on the computer
          that reads that code. The code is never typed into a chat.
        </li>
      </ol>
    </details>
  </section>

  <section class="mt-16 flex flex-wrap items-center gap-3 rounded-2xl border bg-muted/30 p-6">
    <Terminal size={22} class="text-muted-foreground" />
    <p class="flex-1 text-sm text-muted-foreground">
      The Mac download appears here once the app is signed and notarised by Apple, so your Mac will open it without
      workarounds.
    </p>
    <CompanionDownload size="default" early={false} />
  </section>
</div>
