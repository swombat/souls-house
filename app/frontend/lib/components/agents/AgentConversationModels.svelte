<script>
  // Which models people may pick for this resident in a single conversation,
  // and whether the resident may change its own. The backend's rules: same
  // provider as the default model, no house models, the default excluded.
  import { Label } from '$lib/components/shadcn/label';
  import { Switch } from '$lib/components/shadcn/switch';
  import { findModel } from '$lib/agent-models';
  import { CaretDown } from 'phosphor-svelte';

  // maxSwitchableModels is the server's limit (Agent::ModelSwitching), passed
  // in so the form and the save agree on one number.
  let {
    form,
    groupedModels = {},
    defaultModelId = null,
    agentName = 'this resident',
    maxSwitchableModels = null,
  } = $props();

  const HOUSE_GROUP = 'On the house';

  const providerOf = (id) => (id && id.includes('/') ? id.slice(0, id.indexOf('/')) : null);
  const isHouse = (id, group) => group === HOUSE_GROUP || providerOf(id) === 'house';

  // House offerings arrive in grouped_models under "On the house", with ids
  // under "house/" (HouseInference::Offering.models).
  const defaultIsHouse = $derived(
    providerOf(defaultModelId) === 'house' ||
      (groupedModels[HOUSE_GROUP] || []).some((m) => m.model_id === defaultModelId)
  );
  const defaultLabel = $derived(findModel(groupedModels, defaultModelId)?.label || defaultModelId);

  // grouped_models lists some models twice (a "Top Models" group and their
  // provider's group), so keep the first entry per id.
  const candidates = $derived.by(() => {
    const family = providerOf(defaultModelId);
    if (!family || defaultIsHouse) return [];
    const seen = new Set();
    const out = [];
    for (const [group, models] of Object.entries(groupedModels)) {
      for (const model of models) {
        if (seen.has(model.model_id)) continue;
        if (isHouse(model.model_id, group)) continue;
        // The server marks models a conversation can actually run on.
        if (model.switchable === false) continue;
        if (model.model_id === defaultModelId || providerOf(model.model_id) !== family) continue;
        seen.add(model.model_id);
        out.push(model);
      }
    }
    return out;
  });

  // Listed ids that are no longer offered here (for example after the default
  // changed provider). Shown so they can be removed; the backend reports them
  // as a problem if a conversation tries to use one.
  const staleIds = $derived(
    ($form.agent.switchable_model_ids || []).filter(
      (id) => id !== defaultModelId && !candidates.some((m) => m.model_id === id)
    )
  );

  const selectedCount = $derived(($form.agent.switchable_model_ids || []).filter((id) => id !== defaultModelId).length);
  // At the limit only the unticked boxes are disabled, so an owner can untick
  // one and tick its replacement before saving (#601).
  const atLimit = $derived(maxSwitchableModels != null && selectedCount >= maxSwitchableModels);
  // Folded away by default; open when something here needs attention.
  let open = $state(
    Boolean($form.errors?.switchable_model_ids || $form.errors?.model_efforts) ||
      ($form.agent.switchable_model_ids || []).some(
        (id) => id !== defaultModelId && !candidates.some((m) => m.model_id === id)
      )
  );

  // Each ticked model's own effort. "default" is the model's profile default
  // and isn't stored; the server drops the effort of a model taken off the list.
  const effortFor = (id) => $form.agent.model_efforts?.[id] || 'default';

  function setEffort(id, value) {
    const { [id]: _previous, ...rest } = $form.agent.model_efforts || {};
    $form.agent.model_efforts = value === 'default' ? rest : { ...rest, [id]: value };
  }

  const defaultEffortLabel = (reasoning) =>
    reasoning.options.find((option) => option.value === reasoning.default)?.label || reasoning.default;

  function toggle(id, checked) {
    const current = $form.agent.switchable_model_ids || [];
    $form.agent.switchable_model_ids = checked ? [...new Set([...current, id])] : current.filter((x) => x !== id);
  }
</script>

<div class="border-t pt-4">
  <button
    type="button"
    class="flex w-full items-center justify-between gap-3 text-left"
    aria-expanded={open}
    aria-controls="additional-models"
    onclick={() => (open = !open)}>
    <span class="space-y-0.5">
      <span class="block text-sm font-medium">Additional available models</span>
      <span class="block text-xs text-muted-foreground">
        {selectedCount === 0
          ? `Off: only ${defaultLabel || 'the default model'} is used.`
          : `${selectedCount} more ${selectedCount === 1 ? 'model' : 'models'} people can switch to in a conversation.`}
      </span>
    </span>
    <CaretDown size={16} class="shrink-0 transition-transform {open ? 'rotate-180' : ''}" />
  </button>

  {#if open}
    <div id="additional-models" class="mt-4 space-y-4">
      <p class="text-sm text-muted-foreground">
        Ticking a model here lets the people in a conversation switch {agentName} to it from {agentName}'s button in the
        room, for that conversation only. The effort beside a ticked model is what {agentName} runs at on it, unless a conversation
        chooses another. {defaultLabel} stays the default everywhere else, and switching keeps the conversation's session.
      </p>

      {#if defaultIsHouse}
        <p class="text-sm text-muted-foreground rounded border bg-muted/30 p-4">
          Conversation models are not available while the default is a house model.
        </p>
      {:else if candidates.length === 0}
        <p class="text-sm text-muted-foreground rounded border bg-muted/30 p-4">
          No other models from the same provider as {defaultLabel} are available.
        </p>
      {:else}
        <fieldset class="rounded border bg-muted/30 p-4">
          <legend class="sr-only">Models people can pick for {agentName} in a conversation</legend>
          {#if maxSwitchableModels != null}
            <p class="mb-3 text-sm text-muted-foreground" data-testid="conversation-models-count" aria-live="polite">
              {selectedCount} of {maxSwitchableModels} chosen.{atLimit
                ? ' That is the most a resident can have; untick one to choose another.'
                : ''}
            </p>
          {/if}
          <div class="grid gap-2 sm:grid-cols-2">
            {#each candidates as model (model.model_id)}
              {@const checked = ($form.agent.switchable_model_ids || []).includes(model.model_id)}
              <div class="space-y-1">
                <label
                  class="flex items-center gap-2 text-sm {atLimit && !checked
                    ? 'cursor-not-allowed opacity-50'
                    : 'cursor-pointer'}">
                  <input
                    type="checkbox"
                    class="size-4 accent-primary"
                    {checked}
                    disabled={atLimit && !checked}
                    onchange={(event) => toggle(model.model_id, event.currentTarget.checked)} />
                  <span>{model.label}</span>
                </label>
                {#if checked && model.reasoning?.options?.length > 1}
                  <select
                    class="ml-6 h-8 rounded-md border border-input bg-background pl-2 pr-8 text-xs"
                    aria-label="{model.reasoning.label} on {model.label}"
                    value={effortFor(model.model_id)}
                    onchange={(event) => setEffort(model.model_id, event.currentTarget.value)}>
                    <option value="default"
                      >{model.reasoning.label}: default ({defaultEffortLabel(model.reasoning)})</option>
                    {#each model.reasoning.options as option (option.value)}
                      <option value={option.value}>{model.reasoning.label}: {option.label}</option>
                    {/each}
                  </select>
                {/if}
              </div>
            {/each}
          </div>
        </fieldset>
      {/if}

      {#if staleIds.length > 0}
        <div
          class="rounded border border-amber-500/60 bg-amber-50 p-3 text-sm text-amber-800 dark:bg-amber-950/30 dark:text-amber-300">
          <p>These listed models no longer match the default model's provider. Conversations cannot use them.</p>
          <ul class="mt-1 space-y-1">
            {#each staleIds as id (id)}
              <li class="flex items-center gap-2">
                <span>{findModel(groupedModels, id)?.label || id}</span>
                <button type="button" class="text-xs underline underline-offset-2" onclick={() => toggle(id, false)}
                  >Remove</button>
              </li>
            {/each}
          </ul>
        </div>
      {/if}

      {#if $form.errors?.switchable_model_ids}
        <p class="text-sm text-destructive">{$form.errors.switchable_model_ids}</p>
      {/if}
      {#if $form.errors?.model_efforts}
        <p class="text-sm text-destructive">{$form.errors.model_efforts}</p>
      {/if}

      <div class="flex items-center justify-between gap-6 rounded border bg-muted/30 p-4">
        <div class="space-y-1">
          <Label for="resident_may_switch_model"
            >Let {agentName} change its own model and effort in a conversation</Label>
          <p class="text-sm text-muted-foreground">
            It picks a model from the same list, and any effort that model offers. The change applies from its next turn
            and never starts one.
          </p>
        </div>
        <Switch
          id="resident_may_switch_model"
          checked={$form.agent.resident_may_switch_model}
          onCheckedChange={(checked) => ($form.agent.resident_may_switch_model = checked)} />
      </div>
    </div>
  {/if}
</div>
