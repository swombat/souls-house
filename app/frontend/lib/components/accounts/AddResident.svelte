<script>
  import { Plus } from 'phosphor-svelte';
  import { Button } from '$lib/components/shadcn/button/index.js';

  // Residents of this account the computer doesn't serve yet. Adding one
  // grants nothing: their switches appear above, all off.
  let { device, busy = false, onadd } = $props();
</script>

<section class="rounded-xl border border-dashed px-4 py-3" data-testid="add-resident">
  <p class="text-sm font-medium">Add a resident</p>
  <p class="mt-0.5 text-xs text-muted-foreground">
    They can see this computer, but can't use Chrome, apps, commands or folders until you turn those on. Work running on
    {device.name} now is stopped.
  </p>
  <div class="mt-2 flex flex-wrap gap-2">
    {#each device.addable_residents as resident (resident.id)}
      <Button variant="outline" size="sm" disabled={busy} onclick={() => onadd(resident.id)}>
        <Plus size={14} />
        {resident.name}
      </Button>
    {/each}
  </div>
</section>
