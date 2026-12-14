<script>
  import { writable } from 'svelte/store';
  import AgentConversationModels from '../app/frontend/lib/components/agents/AgentConversationModels.svelte';
  let { selected = [], max = 8 } = $props();
  const models = Array.from({ length: 10 }, (_, i) => ({ model_id: `anthropic/m${i + 1}`, label: `Model ${i + 1}` }));
  const groupedModels = { Anthropic: [{ model_id: 'anthropic/default', label: 'Default model' }, ...models] };
  const form = writable({ agent: { switchable_model_ids: selected, resident_may_switch_model: false }, errors: {} });
</script>

<div class="max-w-2xl p-6">
  <AgentConversationModels {form} {groupedModels} defaultModelId="anthropic/default" maxSwitchableModels={max} />
  <p data-testid="saved-ids">{($form.agent.switchable_model_ids || []).join(',')}</p>
</div>
