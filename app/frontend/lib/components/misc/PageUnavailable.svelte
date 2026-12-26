<script>
  import { Button } from '$lib/components/shadcn/button/index.js';
</script>

<div class="mx-auto max-w-2xl px-6 py-16" role="alert">
  <h1 class="text-2xl font-bold">This page didn't load</h1>
  <p class="mt-3 text-muted-foreground">Part of it couldn't be downloaded. Reloading usually fixes it.</p>
  <Button class="mt-6" onclick={() => window.location.reload()}>Reload</Button>
</div>
