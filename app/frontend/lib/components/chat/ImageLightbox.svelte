<script>
  import * as Drawer from '$lib/components/shadcn/drawer';
  import { X, DownloadSimple, ArrowSquareOut, CaretLeft, CaretRight } from 'phosphor-svelte';
  import { Button } from '$lib/components/shadcn/button/index.js';
  import { imageZoom } from '$lib/image-zoom.js';

  // `files` are the images of one post; left and right move between them.
  let { open = $bindable(false), file = $bindable(null), files = [] } = $props();

  // Use preview URL if available, otherwise fall back to original
  const imageUrl = $derived(file?.preview_url || file?.url);
  // A new image, or reopening the drawer, starts unzoomed.
  const zoomKey = $derived(open ? imageUrl : null);

  const index = $derived(files.findIndex((candidate) => candidate.id === file?.id));
  const several = $derived(files.length > 1 && index >= 0);
  const previous = $derived(several ? files[index - 1] : null);
  const next = $derived(several ? files[index + 1] : null);

  function step(direction) {
    const target = direction > 0 ? next : previous;
    if (target) file = target;
  }

  function onkeydown(event) {
    if (!open || event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
    if (event.key !== 'ArrowLeft' && event.key !== 'ArrowRight') return;
    if (!several) return;
    event.preventDefault();
    step(event.key === 'ArrowRight' ? 1 : -1);
  }

  // Fetch the neighbours so a step shows its picture at once.
  $effect(() => {
    if (!open) return;
    for (const neighbour of [previous, next]) {
      if (neighbour) new Image().src = neighbour.preview_url || neighbour.url;
    }
  });
</script>

<svelte:window {onkeydown} />

<!-- aria-disabled, not disabled: a button that goes dead under focus swallows the arrow keys. -->
{#snippet stepButton(direction, target, label, Icon, side)}
  <button
    type="button"
    onclick={() => step(direction)}
    aria-label={label}
    aria-disabled={!target}
    data-vaul-no-drag
    class="absolute {side} top-1/2 -translate-y-1/2 z-10 flex size-11 items-center justify-center rounded-full border border-border bg-background/80 text-foreground shadow-md backdrop-blur-sm transition hover:bg-background focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring aria-disabled:opacity-30 aria-disabled:cursor-default">
    <Icon size={22} weight="bold" />
  </button>
{/snippet}

<Drawer.Root bind:open direction="bottom">
  <Drawer.Content class="max-h-[85vh]">
    <div class="flex flex-col h-full">
      <Drawer.Header class="flex-row items-center justify-between px-4 py-3 border-b text-left">
        <div class="flex-1 min-w-0">
          <Drawer.Title class="text-sm font-medium truncate">
            {file?.filename ?? 'Image'}
          </Drawer.Title>
          {#if several}
            <p class="text-xs text-muted-foreground" aria-live="polite" data-testid="image-lightbox-position">
              {index + 1} of {files.length}
            </p>
          {/if}
        </div>
        <div class="flex items-center gap-2 ml-4">
          <a
            href={file?.url}
            download={file?.filename}
            class="p-2 rounded-md hover:bg-muted transition-colors"
            title="Download original">
            <DownloadSimple size={20} />
          </a>
          <Drawer.Close class="p-2 rounded-md hover:bg-muted transition-colors">
            <X size={20} />
          </Drawer.Close>
        </div>
      </Drawer.Header>
      <div class="flex-1 overflow-auto p-4 flex flex-col items-center justify-center bg-muted/30 gap-4">
        {#if imageUrl}
          <div class="relative w-full">
            <!-- data-vaul-no-drag: a pinch or pan on the image must not drag the drawer shut.
                 With several images the frame keeps one height, so the buttons stay put. -->
            <div
              class="w-full flex items-center justify-center overflow-hidden select-none {several ? 'h-[60vh]' : ''}"
              data-vaul-no-drag
              data-testid="image-lightbox-zoom"
              use:imageZoom={{ key: zoomKey, onswipe: step }}>
              <!-- Keyed, so a slow image never sits under the next one's name. -->
              {#key imageUrl}
                <img
                  src={imageUrl}
                  alt={file?.filename}
                  draggable="false"
                  data-zoom-target
                  class="max-w-full max-h-[60vh] object-contain rounded-lg shadow-lg origin-center will-change-transform" />
              {/key}
            </div>
            {#if several}
              {@render stepButton(-1, previous, 'Previous image', CaretLeft, 'left-1')}
              {@render stepButton(1, next, 'Next image', CaretRight, 'right-1')}
            {/if}
          </div>
        {/if}
        {#if file?.url && file?.preview_url}
          <a
            href={file.url}
            target="_blank"
            rel="noopener noreferrer"
            class="inline-flex items-center gap-2 text-sm text-muted-foreground hover:text-foreground transition-colors">
            <ArrowSquareOut size={16} />
            View full size original
          </a>
        {/if}
      </div>
    </div>
  </Drawer.Content>
</Drawer.Root>
