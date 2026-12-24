<script>
  // A device's name on the Computers page, with a pencil to change it. The
  // pencil shows on hover where there is a mouse, and always on a phone. It
  // sits inside the card's `group/device`; on a computer's card everything
  // above the open/close button ignores the pointer, so the controls here
  // take it back.
  import { tick } from 'svelte';
  import { Check, PencilSimple, X } from 'phosphor-svelte';
  import { Button } from '$lib/components/shadcn/button/index.js';
  import { Input } from '$lib/components/shadcn/input/index.js';

  let { device, manages = false, busy = false, onsend } = $props();

  let editing = $state(false);
  let name = $state('');
  let input = $state(null);
  let pencil = $state(null);

  async function start() {
    name = device.name;
    editing = true;
    await tick();
    input?.focus();
    input?.select();
  }

  async function stop() {
    editing = false;
    await tick();
    pencil?.focus();
  }

  function save(event) {
    event.preventDefault();
    const next = name.trim();
    if (!next || busy) return;
    if (next === device.name) return stop();
    // The field stays open until the server has answered, so the old name
    // doesn't flash back in between.
    onsend({ control: 'rename', name: next }, stop);
  }

  function onkeydown(event) {
    if (event.key !== 'Escape') return;
    event.preventDefault();
    stop();
  }
</script>

{#if editing}
  <form class="pointer-events-auto -my-1 flex w-full max-w-sm items-center gap-1" onsubmit={save}>
    <Input
      bind:ref={input}
      bind:value={name}
      {onkeydown}
      maxlength={100}
      aria-label="Name of this device"
      autocomplete="off"
      class="h-8 min-w-0 flex-1" />
    <Button type="submit" size="sm" class="size-8 shrink-0 p-0" disabled={busy || !name.trim()} aria-label="Save name">
      <Check size={16} />
    </Button>
    <Button
      type="button"
      variant="ghost"
      size="sm"
      class="size-8 shrink-0 p-0"
      onclick={stop}
      aria-label="Cancel renaming">
      <X size={16} />
    </Button>
  </form>
{:else}
  <div class="flex min-w-0 max-w-full items-center gap-0.5">
    <h3 class="truncate font-semibold leading-snug">{device.name}</h3>
    {#if manages}
      <Button
        bind:ref={pencil}
        variant="ghost"
        size="sm"
        class="pointer-events-auto -my-1.5 size-8 shrink-0 p-0 text-muted-foreground transition-opacity focus-visible:opacity-100 group-hover/device:opacity-100 [@media(hover:hover)]:size-6 [@media(hover:hover)]:opacity-0"
        disabled={busy}
        onclick={start}
        aria-label="Rename {device.name}">
        <PencilSimple size={14} />
      </Button>
    {/if}
  </div>
{/if}
