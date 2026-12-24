<script>
  import { onMount } from 'svelte';
  import { Switch } from '$lib/components/shadcn/switch';
  import { micOpensOnHover, setMicOpensOnHover } from '$lib/mic-head-start';

  let { userId } = $props();

  let on = $state(false);
  let failed = $state(false);

  onMount(() => (on = micOpensOnHover(userId)));

  function choose(checked) {
    failed = !setMicOpensOnHover(userId, checked);
    on = micOpensOnHover(userId);
  }
</script>

<section class="mt-12 max-w-2xl rounded-md border p-6" data-testid="mic-hover-setting">
  <h2 id="mic-hover-title" class="mb-2 text-lg font-semibold">Start voice notes sooner</h2>
  <div class="flex items-start justify-between gap-6">
    <p id="mic-hover-description" class="text-muted-foreground text-sm">
      Switch the microphone on when your mouse rests on the microphone button, before you click. Your browser will show
      that the microphone is on. Nothing is recorded until you click, and it switches off when the mouse moves away.
      This applies to you in this browser only, once it is allowed to use your microphone.
    </p>
    <Switch
      checked={on}
      onCheckedChange={choose}
      aria-labelledby="mic-hover-title"
      aria-describedby="mic-hover-description" />
  </div>
  {#if failed}
    <p class="mt-3 text-sm text-destructive" role="alert">This browser would not save that choice.</p>
  {/if}
</section>
