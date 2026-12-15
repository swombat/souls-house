<script>
  // A small amber mark on a recording whose speakers aren't all named yet:
  // a dashed figure (someone not yet known) and how many are waiting.
  // With `href` it is a link to the recording's Speakers, the picker ready.
  import { Link } from '@inertiajs/svelte';
  import { UserCircleDashed } from 'phosphor-svelte';

  let { count = 0, size = 'sm', href = null, class: extra = '' } = $props();

  const label = $derived(count === 1 ? '1 speaker to name' : `${count} speakers to name`);
  const look = $derived(
    `inline-flex shrink-0 items-center gap-0.5 rounded-full bg-amber-100 px-1.5 py-0.5 font-medium tabular-nums text-amber-800 dark:bg-amber-950 dark:text-amber-300 ${
      size === 'sm' ? 'text-[11px] leading-none' : 'text-xs'
    } ${extra}`
  );
</script>

{#snippet inside()}
  <UserCircleDashed class={size === 'sm' ? 'size-3.5' : 'size-4'} weight="bold" aria-hidden="true" />
  {#if size !== 'sm'}{label}{:else}{count}{/if}
{/snippet}

{#if count > 0 && href}
  <Link
    {href}
    class="{look} hover:bg-amber-200 dark:hover:bg-amber-900 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
    title={`${label}: name them`}
    aria-label={label}
    data-testid="field-unnamed-speakers">
    {@render inside()}
  </Link>
{:else if count > 0}
  <span class={look} title={label} aria-label={label} data-testid="field-unnamed-speakers">
    {@render inside()}
  </span>
{/if}
