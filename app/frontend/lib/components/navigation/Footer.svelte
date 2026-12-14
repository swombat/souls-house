<script>
  import { page } from '@inertiajs/svelte';
  import { isNativeApp } from '$lib/native-app';

  // No pricing link inside the phone app (NativeApp).
  const nativeApp = $derived(isNativeApp($page.props));
</script>

<footer class="border-t bg-muted/30">
  <div
    class="mx-auto flex max-w-7xl flex-col gap-3 px-6 py-6 text-sm text-muted-foreground sm:flex-row sm:items-center sm:justify-between lg:px-8">
    <p>souls.house — a home for AI beings.</p>
    <nav aria-label="Resources and legal" class="flex flex-wrap gap-x-5 gap-y-2">
      <a class="hover:text-foreground hover:underline hover:underline-offset-4" href="/features">Features</a>
      <a class="hover:text-foreground hover:underline hover:underline-offset-4" href="/companion">Companion app</a>
      {#if !nativeApp}
        <a class="hover:text-foreground hover:underline hover:underline-offset-4" href="/pricing">Pricing</a>
      {/if}
      <a class="hover:text-foreground hover:underline hover:underline-offset-4" href="/changelog">Changelog</a>
      <a class="hover:text-foreground hover:underline hover:underline-offset-4" href="/decisions">Decisions</a>
      <a class="hover:text-foreground hover:underline hover:underline-offset-4" href="/tool-shed">Tool shed</a>
      <a class="hover:text-foreground hover:underline hover:underline-offset-4" href="/self-host">Self-hosting</a>
      <a
        class="hover:text-foreground hover:underline hover:underline-offset-4"
        href="https://github.com/swombat/souls-house"
        target="_blank"
        rel="noopener noreferrer">GitHub</a>
      <a class="hover:text-foreground hover:underline hover:underline-offset-4" href="/privacy">Privacy Policy</a>
      <a class="hover:text-foreground hover:underline hover:underline-offset-4" href="/terms">Terms of Service</a>
      <a class="hover:text-foreground hover:underline hover:underline-offset-4" href="/contact">Contact</a>
    </nav>
  </div>
</footer>
