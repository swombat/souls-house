<script>
  // The model a resident will use for its next turn in this conversation,
  // next to its Ask button. While a turn runs, what is running now and what
  // is selected next are shown as two facts: the running turn is never
  // relabelled.
  import * as DropdownMenu from '$lib/components/shadcn/dropdown-menu/index.js';
  import { CaretDown, Spinner, Warning } from 'phosphor-svelte';
  import { shortModelLabel } from '$lib/short-model-label.js';

  let { agent, selection, running = false, runningLabel = null, saving = false, onselect } = $props();

  const DEFAULT_VALUE = 'default';

  // Paid models (jNyPne) are their own group: billed per use to the
  // account's OpenRouter key, never the subscription.
  const subscriptionChoices = $derived((selection.choices || []).filter((choice) => !choice.paid));
  const paidChoices = $derived((selection.choices || []).filter((choice) => choice.paid));

  const nextLabel = $derived(selection.label || selection.model_id);
  // A seat pinned to the default model by name differs from one following
  // the default; seat_model_id says which (null means following).
  const currentValue = $derived(
    selection.seat_model_id ?? (selection.selected_by_conversation ? selection.model_id : DEFAULT_VALUE)
  );
  // A chosen effort is named on the button; the usual one is in the menu.
  const effortSuffix = $derived(selection.seat_effort ? ` · ${effortLabel(selection.seat_effort)}` : '');
  const triggerText = $derived(`${running ? 'Next: ' : ''}${nextLabel}${effortSuffix}`);
  // Phones get the label without the family prefix ("Opus 5.5", "Sol 6.1").
  const shortTriggerText = $derived(`${running ? 'Next: ' : ''}${shortModelLabel(nextLabel)}${effortSuffix}`);
  // Effort belongs to the model it was chosen with, so choosing one sends the
  // model too. Without a choice here the resident's usual effort applies: the
  // one on its settings page for this model, or the model's own default.
  const effortOptions = $derived(selection.effort_options?.options || []);
  const effortLabel = (value) => {
    const effort = !value || value === 'default' ? selection.effort_options?.default : value;
    return effortOptions.find((option) => option.value === effort)?.label || effort;
  };

  const triggerTitle = $derived.by(() => {
    if (selection.problem) return `${selection.problem}. Choose another model or use ${agent.name}'s default.`;
    if (running) {
      const now = runningLabel ? `Running now on ${runningLabel}` : 'Running now';
      return `${now}; ${nextLabel} selected for the next turn`;
    }
    if (selection.selected_by_conversation) {
      const at = selection.seat_effort ? ` at ${effortLabel(selection.seat_effort)} effort` : '';
      return `${nextLabel}${at} selected in this conversation. ${agent.name}'s default is ${selection.default_label}.`;
    }
    if (selection.seat_effort) {
      return `${agent.name} uses its default, ${selection.default_label}, at ${effortLabel(selection.seat_effort)} effort in this conversation.`;
    }
    return `${agent.name} uses its default, ${selection.default_label}. Choose a model for this conversation.`;
  });

  function chooseEffort(value) {
    if (saving) return;
    onselect?.(selection.model_id, value);
  }

  function choose(value) {
    // The server treats a repeat selection as a no-op, so don't second-guess
    // it here: this browser's idea of the current value may be stale.
    if (saving) return;
    onselect?.(value);
  }
</script>

<DropdownMenu.Root>
  <DropdownMenu.Trigger
    disabled={saving}
    aria-label={`Model for ${agent.name}: ${triggerTitle}`}
    title={triggerTitle}
    class="inline-flex h-8 max-w-[10rem] md:max-w-[14rem] items-center gap-1 rounded-r-md border border-l-0 px-2 text-xs
           shadow-xs outline-none transition-colors focus-visible:ring-2 focus-visible:ring-ring disabled:opacity-50
           {selection.problem
      ? 'border-amber-500 bg-amber-50 text-amber-800 hover:bg-amber-100 dark:bg-amber-950/40 dark:text-amber-300'
      : 'border-input bg-background text-muted-foreground hover:bg-accent hover:text-accent-foreground'}">
    {#if saving}
      <Spinner size={12} class="animate-spin shrink-0" />
    {:else if selection.problem}
      <Warning size={12} weight="bold" class="shrink-0" />
    {/if}
    <span class="truncate md:hidden" data-testid="model-trigger-short">{shortTriggerText}</span>
    <span class="truncate hidden md:inline" data-testid="model-trigger-full">{triggerText}</span>
    <CaretDown size={10} class="shrink-0 opacity-60" />
  </DropdownMenu.Trigger>
  <DropdownMenu.Content align="start" class="w-72 max-w-[calc(100vw-2rem)]">
    <DropdownMenu.Label class="text-xs font-normal text-muted-foreground">
      {agent.name}'s model in this conversation
    </DropdownMenu.Label>
    {#if running}
      <p class="px-2 pb-1.5 text-xs text-muted-foreground">
        {runningLabel ? `Running now on ${runningLabel}.` : 'A turn is running now.'} A change applies from the next turn.
      </p>
    {/if}
    {#if selection.problem}
      <p
        class="mx-2 mb-1.5 rounded bg-amber-50 px-2 py-1 text-xs text-amber-800 dark:bg-amber-950/40 dark:text-amber-300">
        {selection.problem}.
      </p>
    {/if}
    <DropdownMenu.Separator />
    <DropdownMenu.RadioGroup value={currentValue} onValueChange={choose}>
      <DropdownMenu.RadioItem value={DEFAULT_VALUE} class="text-sm">
        Use resident default ({selection.default_label})
      </DropdownMenu.RadioItem>
      <DropdownMenu.Separator />
      {#each subscriptionChoices as choice (choice.model_id)}
        <DropdownMenu.RadioItem value={choice.model_id} class="text-sm">{choice.label}</DropdownMenu.RadioItem>
      {/each}
      {#if paidChoices.length > 0}
        <DropdownMenu.Separator />
        <DropdownMenu.Label class="text-xs font-normal text-muted-foreground" data-testid="paid-models-group">
          Paid per use (not on the subscription)
        </DropdownMenu.Label>
        {#each paidChoices as choice (choice.model_id)}
          <DropdownMenu.RadioItem value={choice.model_id} class="text-sm">
            <span class="flex flex-col">
              <span>{choice.label}</span>
              {#if choice.rate}<span class="text-xs text-muted-foreground">{choice.rate}</span>{/if}
            </span>
          </DropdownMenu.RadioItem>
        {/each}
      {/if}
    </DropdownMenu.RadioGroup>
    {#if effortOptions.length > 1 && !selection.problem}
      <DropdownMenu.Separator />
      <DropdownMenu.Label class="text-xs font-normal text-muted-foreground">
        {selection.effort_options.label} on {nextLabel}
      </DropdownMenu.Label>
      <DropdownMenu.RadioGroup
        value={selection.seat_effort ?? DEFAULT_VALUE}
        onValueChange={chooseEffort}
        class="grid grid-cols-2"
        data-testid="model-effort">
        <DropdownMenu.RadioItem value={DEFAULT_VALUE} class="col-span-2 text-sm">
          Usual ({effortLabel(selection.usual_effort)})
        </DropdownMenu.RadioItem>
        {#each effortOptions as option (option.value)}
          <DropdownMenu.RadioItem value={option.value} class="text-sm">{option.label}</DropdownMenu.RadioItem>
        {/each}
      </DropdownMenu.RadioGroup>
    {/if}
  </DropdownMenu.Content>
</DropdownMenu.Root>
