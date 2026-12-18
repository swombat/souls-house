<script>
  import { onMount } from 'svelte';
  import { page } from '@inertiajs/svelte';
  import { Button } from '$lib/components/shadcn/button';
  import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '$lib/components/shadcn/card';
  import { Input } from '$lib/components/shadcn/input';
  import { Label } from '$lib/components/shadcn/label';

  // Where /companion and Settings → Computers send people for the Mac app.
  // Blank keeps every download control at "Mac download coming soon".
  let { form, saves = 0 } = $props();

  const linux = [
    { key: 'installer', label: 'Linux installer (install-linux.sh)' },
    { key: 'amd64', label: 'Linux x86-64' },
    { key: 'arm64', label: 'Linux ARM64' },
  ];
  const windows = [
    { key: 'amd64', label: 'Windows 64-bit (x64)' },
    { key: 'arm64', label: 'Windows ARM64' },
  ];

  // The latest published release, read by the server from GitHub: which saved
  // downloads are behind it, and what it can fill for Linux and Windows. Mac is
  // never filled (signed, notarised and opened on a clean Mac is not something
  // a checksum shows).
  let release = $state(null);
  let reading = $state(false);
  let filled = $state(null);

  async function readRelease() {
    reading = true;
    try {
      const response = await fetch('/admin/settings/companion_release', { headers: { Accept: 'application/json' } });
      release = response.ok
        ? await response.json()
        : { error: `Couldn't read the latest companion release: the house answered ${response.status}`, behind: [] };
    } catch (error) {
      release = { error: `Couldn't read the latest companion release: ${error.message}`, behind: [] };
    } finally {
      reading = false;
    }
  }

  function fillFromRelease() {
    const keys = Object.keys(release?.fills ?? {});
    for (const key of keys) {
      form[`${key}_download_url`] = release.fills[key].url;
      form[`${key}_download_sha256`] = release.fills[key].sha256;
    }
    filled = { tag: release.tag, assets: keys.map((key) => release.fills[key].asset) };
  }

  onMount(readRelease);

  // After a successful save the behind lines are about the old values: read
  // again and drop the fill notice. A save refused by validation leaves both.
  let seenSaves = 0;
  $effect(() => {
    if (saves === seenSaves) return;
    seenSaves = saves;
    filled = null;
    readRelease();
  });
</script>

<Card>
  <CardHeader>
    <CardTitle>Companion download</CardTitle>
    <CardDescription>
      The downloads offered on the companion page and on each account's Computers page. Leave the Mac address blank
      until a Developer ID–signed, notarised build has been opened on a clean Mac; until then every download button
      reads "Mac download coming soon". An unsigned build is never linked here.
    </CardDescription>
  </CardHeader>
  <CardContent class="space-y-2">
    <div class="space-y-2 rounded-md border p-3" data-testid="companion-release">
      {#if reading && !release}
        <p class="text-sm text-muted-foreground">Reading the latest companion release…</p>
      {:else if release?.error}
        <p class="text-sm text-destructive">{release.error}</p>
      {:else if release}
        <p class="text-sm">
          Latest published release: <a class="underline" href={release.html_url} target="_blank" rel="noopener"
            >{release.tag}</a
          >.
        </p>
        {#if release.behind.length}
          <ul class="list-disc pl-5 text-sm text-muted-foreground" aria-label="Downloads behind the latest release">
            {#each release.behind as item (item.key)}
              <li>{item.line}</li>
            {/each}
          </ul>
        {:else}
          <p class="text-sm text-muted-foreground">Every saved download offers {release.tag}.</p>
        {/if}
        <Button
          type="button"
          variant="outline"
          size="sm"
          onclick={fillFromRelease}
          disabled={!Object.keys(release.fills ?? {}).length}>
          Fill Linux and Windows from {release.tag}
        </Button>
        <p class="text-xs text-muted-foreground">
          Fills addresses and checksums from the release's SHA256SUMS; nothing is saved until you save. Neither Mac
          download is touched.
        </p>
        {#if filled}
          <p class="text-sm" role="status">
            Filled {filled.assets.length} from {filled.tag}: {filled.assets.join(', ') || 'nothing'}. Read them, then
            save.
          </p>
        {/if}
        {#each release.unfilled ?? [] as item (item.key)}
          <p class="text-sm text-destructive">Not filled, {item.asset ?? item.key}: {item.reason}.</p>
        {/each}
      {/if}
      {#if release?.error}
        <Button type="button" variant="outline" size="sm" onclick={readRelease} disabled={reading}>Try again</Button>
      {/if}
    </div>
    <Label for="companion_mac_download_url">Mac download address (https)</Label>
    <Input
      id="companion_mac_download_url"
      type="url"
      bind:value={form.companion_mac_download_url}
      placeholder="Blank: coming soon" />
    {#if $page.props.errors?.companion_mac_download_url}
      <p class="text-sm text-destructive">{$page.props.errors.companion_mac_download_url.join(', ')}</p>
    {/if}
    <div class="space-y-2 border-t pt-4">
      <p class="text-sm text-muted-foreground">
        Early build (unsigned, not notarised). Offered under the main button as "Download it early", with a notice of
        what macOS will do and the checksum beside it. Set both or neither; leave blank to offer nothing early.
      </p>
      <Label for="companion_mac_early_download_url">Early download address (https)</Label>
      <Input
        id="companion_mac_early_download_url"
        type="url"
        bind:value={form.companion_mac_early_download_url}
        placeholder="Blank: no early download" />
      {#if $page.props.errors?.companion_mac_early_download_url}
        <p class="text-sm text-destructive">{$page.props.errors.companion_mac_early_download_url.join(', ')}</p>
      {/if}
      <Label for="companion_mac_early_download_sha256">Its sha256</Label>
      <Input
        id="companion_mac_early_download_sha256"
        class="font-mono"
        bind:value={form.companion_mac_early_download_sha256}
        placeholder="64 hex characters" />
      {#if $page.props.errors?.companion_mac_early_download_sha256}
        <p class="text-sm text-destructive">{$page.props.errors.companion_mac_early_download_sha256.join(', ')}</p>
      {/if}
    </div>
    <div class="space-y-2 border-t pt-4">
      <p class="text-sm text-muted-foreground">
        Linux (no signing step). Shown beside the Mac download on every computer, each with its checksum. Set the
        address and sha256 of the versioned installer or each release tarball together, or leave both blank to hide that
        one.
      </p>
      {#each linux as item (item.key)}
        <Label for="companion_linux_{item.key}_download_url">{item.label} address (https)</Label>
        <Input
          id="companion_linux_{item.key}_download_url"
          type="url"
          bind:value={form[`companion_linux_${item.key}_download_url`]}
          placeholder="Blank: not offered" />
        {#if $page.props.errors?.[`companion_linux_${item.key}_download_url`]}
          <p class="text-sm text-destructive">
            {$page.props.errors[`companion_linux_${item.key}_download_url`].join(', ')}
          </p>
        {/if}
        <Label for="companion_linux_{item.key}_download_sha256">Its sha256</Label>
        <Input
          id="companion_linux_{item.key}_download_sha256"
          class="font-mono"
          bind:value={form[`companion_linux_${item.key}_download_sha256`]}
          placeholder="64 hex characters" />
        {#if $page.props.errors?.[`companion_linux_${item.key}_download_sha256`]}
          <p class="text-sm text-destructive">
            {$page.props.errors[`companion_linux_${item.key}_download_sha256`].join(', ')}
          </p>
        {/if}
      {/each}
    </div>
    <div class="space-y-2 border-t pt-4">
      <p class="text-sm text-muted-foreground">
        Windows (unsigned, per-user, read-only). Shown beside the Mac download on every computer, with a plain
        SmartScreen warning and each installer's checksum. Set the address and sha256 together, or leave both blank to
        hide that one. Leave blank until the release asset downloads without a GitHub login.
      </p>
      {#each windows as item (item.key)}
        <Label for="companion_windows_{item.key}_download_url">{item.label} address (https)</Label>
        <Input
          id="companion_windows_{item.key}_download_url"
          type="url"
          bind:value={form[`companion_windows_${item.key}_download_url`]}
          placeholder="Blank: not offered" />
        {#if $page.props.errors?.[`companion_windows_${item.key}_download_url`]}
          <p class="text-sm text-destructive">
            {$page.props.errors[`companion_windows_${item.key}_download_url`].join(', ')}
          </p>
        {/if}
        <Label for="companion_windows_{item.key}_download_sha256">Its sha256</Label>
        <Input
          id="companion_windows_{item.key}_download_sha256"
          class="font-mono"
          bind:value={form[`companion_windows_${item.key}_download_sha256`]}
          placeholder="64 hex characters" />
        {#if $page.props.errors?.[`companion_windows_${item.key}_download_sha256`]}
          <p class="text-sm text-destructive">
            {$page.props.errors[`companion_windows_${item.key}_download_sha256`].join(', ')}
          </p>
        {/if}
      {/each}
    </div>
  </CardContent>
</Card>
