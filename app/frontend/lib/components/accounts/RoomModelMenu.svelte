<script>
  // What one resident starts on in new conversations in one room: a model, an
  // effort, or both. Without either, the resident's own defaults.
  import * as DropdownMenu from '$lib/components/shadcn/dropdown-menu/index.js';
  import ModelEffortChoices from '$lib/components/chat/ModelEffortChoices.svelte';
  import { effortLabel } from '$lib/effort-label.js';
  import { CaretDown } from 'phosphor-svelte';

  // entry is the room's stored choice, or undefined.
  let { resident, roomName, entry, disabled = false, onselect } = $props();

  const DEFAULT_MODEL = 'default';
  const modelValue = $derived(entry?.model_id || DEFAULT_MODEL);
  // The default comes first in the resident's choices.
  const model = $derived(
    resident.choices.find((choice) => choice.model_id === entry?.model_id) ||
      (entry?.model_id ? null : resident.choices[0])
  );
  const effort = $derived(entry?.reasoning_effort ? effortLabel(model?.effort_options, entry.reasoning_effort) : null);
  const modelText = $derived(entry?.model_id ? entry.label : 'Default');
  const text = $derived(effort ? `${modelText} · ${effort}` : modelText);
  const title = $derived(
    `${resident.name}: ${entry?.model_id ? entry.label : `${resident.default_label} (default)`}${effort ? `, ${effort} effort` : ''}`
  );
  const dotClass = $derived(
    resident.colour ? `text-${resident.colour}-600 dark:text-${resident.colour}-400` : 'text-muted-foreground'
  );
</script>

<DropdownMenu.Root>
  <DropdownMenu.Trigger
    {disabled}
    {title}
    aria-label={`${resident.name}'s model in ${roomName}`}
    class="inline-flex h-8 w-full max-w-full items-center justify-between gap-1.5 rounded-md border bg-background px-2.5 text-xs shadow-xs
           outline-none transition-colors hover:bg-accent focus-visible:ring-2 focus-visible:ring-ring disabled:cursor-not-allowed
           disabled:opacity-50 sm:w-auto sm:max-w-[17rem] {entry?.problem ? 'border-destructive' : 'border-input'}">
    <span class="flex min-w-0 items-center gap-1.5">
      <span
        data-testid="room-model-dot"
        class={`inline-block size-2 shrink-0 rounded-full bg-current ${dotClass}`}
        aria-hidden="true"></span>
      <span class="shrink-0 text-muted-foreground">{resident.name}:</span>
      <span class={`min-w-0 truncate ${entry ? 'font-medium text-foreground' : 'text-muted-foreground'}`}>{text}</span>
    </span>
    <CaretDown size={12} class="shrink-0 opacity-50" />
  </DropdownMenu.Trigger>
  <DropdownMenu.Content align="start" class="w-72 max-w-[calc(100vw-2rem)]">
    <DropdownMenu.Label class="text-xs font-normal text-muted-foreground">
      {resident.name} in new conversations in {roomName}
    </DropdownMenu.Label>
    <DropdownMenu.RadioGroup value={modelValue} onValueChange={(value) => onselect?.(value)}>
      <DropdownMenu.RadioItem value={DEFAULT_MODEL}>{resident.default_label} (default)</DropdownMenu.RadioItem>
      {#each resident.choices.slice(1) as choice (choice.model_id)}
        <DropdownMenu.RadioItem value={choice.model_id}>{choice.label}</DropdownMenu.RadioItem>
      {/each}
    </DropdownMenu.RadioGroup>
    {#if model}
      <ModelEffortChoices
        config={model.effort_options}
        modelLabel={model.label}
        effort={entry?.reasoning_effort}
        usual={model.usual_effort}
        onselect={(value) => onselect?.(modelValue, value)} />
    {/if}
  </DropdownMenu.Content>
</DropdownMenu.Root>
