<script>
  // The effort part of a model menu: the usual effort first, then each one the
  // model offers. Used for one conversation and for a room's starting effort.
  import * as DropdownMenu from '$lib/components/shadcn/dropdown-menu/index.js';
  import { effortLabel } from '$lib/effort-label.js';

  // config is the model's { label, default, options }; effort is the chosen
  // value, or null at the usual one.
  let { config, modelLabel, effort = null, usual = null, onselect } = $props();

  const USUAL = 'default';
</script>

{#if config?.options?.length > 1}
  <DropdownMenu.Separator />
  <DropdownMenu.Label class="text-xs font-normal text-muted-foreground"
    >{config.label} on {modelLabel}</DropdownMenu.Label>
  <DropdownMenu.RadioGroup
    value={effort ?? USUAL}
    onValueChange={onselect}
    class="grid grid-cols-2"
    data-testid="model-effort">
    <DropdownMenu.RadioItem value={USUAL} class="col-span-2 text-sm">
      Usual ({effortLabel(config, usual)})
    </DropdownMenu.RadioItem>
    {#each config.options as option (option.value)}
      <DropdownMenu.RadioItem value={option.value} class="text-sm">{option.label}</DropdownMenu.RadioItem>
    {/each}
  </DropdownMenu.RadioGroup>
{/if}
