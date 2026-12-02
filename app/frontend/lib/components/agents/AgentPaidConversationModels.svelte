<script>
  import { onMount } from 'svelte';
  import * as Alert from '$lib/components/shadcn/alert';
  import { Button } from '$lib/components/shadcn/button';
  import * as Card from '$lib/components/shadcn/card';
  import { Label } from '$lib/components/shadcn/label';
  import { Switch } from '$lib/components/shadcn/switch';
  import { csrfToken } from '$lib/chat-utils';

  // Paid models people can pick for one conversation (jNyPne): billed per use
  // to the account's own OpenRouter key at API rates, not the subscription,
  // under the same cap as the paid fallback. The owner's own switch, separate
  // from the fallback's; saved on the same owner-only endpoint.
  let { url, agentName = 'This resident' } = $props();

  let policy = $state(null);
  let loadError = $state('');
  let saveError = $state('');
  let saving = $state(false);
  let saved = $state(false);
  let enabled = $state(false);
  let selected = $state([]);
  // What was loaded, so a save sends only what the owner changed, with the
  // version it saw; the server refuses it if paid use changed elsewhere.
  let loadedEnabled = false;
  let loadedSelected = [];

  function adopt(json) {
    policy = json;
    enabled = json.paid_selection_enabled;
    selected = (json.paid_model_choices || []).filter((choice) => choice.selected).map((choice) => choice.model_id);
    loadedEnabled = enabled;
    loadedSelected = [...selected];
  }

  function sameIds(a, b) {
    return a.length === b.length && [...a].sort().every((id, i) => id === [...b].sort()[i]);
  }

  function changes() {
    const change = {};
    if (enabled !== loadedEnabled) change.paid_selection_enabled = enabled;
    if (!sameIds(selected, loadedSelected)) change.paid_model_ids = selected;
    return change;
  }

  async function load() {
    loadError = '';
    try {
      const response = await fetch(url, { headers: { Accept: 'application/json' } });
      if (!response.ok) throw new Error(`HTTP ${response.status}`);
      adopt(await response.json());
    } catch (error) {
      loadError = `Couldn't load the paid model settings (${error.message}).`;
    }
  }

  async function save() {
    const change = changes();
    if (Object.keys(change).length === 0) {
      saved = true;
      return;
    }
    saving = true;
    saved = false;
    saveError = '';
    try {
      const response = await fetch(url, {
        method: 'PATCH',
        headers: { 'Content-Type': 'application/json', Accept: 'application/json', 'X-CSRF-Token': csrfToken() },
        body: JSON.stringify({ fallback_policy: { ...change, paid_selection_version: policy.paid_selection_version } }),
      });
      const json = await response.json();
      if (!response.ok) {
        saveError = json.error || `Couldn't save (HTTP ${response.status}).`;
        if (response.status === 409) await load();
        return;
      }
      adopt(json);
      saved = true;
    } catch (error) {
      saveError = `Couldn't save (${error.message}).`;
    } finally {
      saving = false;
    }
  }

  function toggle(id, checked) {
    selected = checked ? [...new Set([...selected, id])] : selected.filter((x) => x !== id);
  }

  onMount(load);
</script>

{#if loadError}
  <Alert.Root variant="destructive"><Alert.Description>{loadError}</Alert.Description></Alert.Root>
{:else if policy?.available && !policy.imported_home}
  <Card.Root data-testid="paid-models-card">
    <Card.Header>
      <Card.Title class="text-lg">Paid per use (not on the subscription)</Card.Title>
      <Card.Description>
        Models people can pick for {agentName} in a single conversation, from {agentName}'s button in the room. Each is
        billed to this account's own OpenRouter key at API rates, not your plan, and counts against the paid fallback's
        cap. A paid model answers only a person's turn: never a rhythm, another resident or a scheduled wake.
      </Card.Description>
    </Card.Header>
    <Card.Content class="space-y-4">
      <div class="flex items-center justify-between gap-3 rounded-md border bg-muted/30 p-4">
        <div class="space-y-1">
          <Label for="paid-models-enabled" id="paid-models-enabled-label">Offer paid models in conversations</Label>
          <p class="text-sm text-muted-foreground">
            Off by default, and separate from the paid fallback. Only the account's owner can change this.
          </p>
        </div>
        <Switch
          id="paid-models-enabled"
          aria-labelledby="paid-models-enabled-label"
          checked={enabled}
          onCheckedChange={(on) => (enabled = on)}
          data-testid="paid-models-enabled" />
      </div>

      <fieldset class="rounded border bg-muted/30 p-4">
        <legend class="sr-only">Paid models people can pick for {agentName}</legend>
        <div class="grid gap-2">
          {#each policy.paid_model_choices as choice (choice.model_id)}
            <label class="flex items-center gap-2 text-sm cursor-pointer">
              <input
                type="checkbox"
                class="size-4 accent-primary"
                checked={selected.includes(choice.model_id)}
                onchange={(event) => toggle(choice.model_id, event.currentTarget.checked)} />
              <span>{choice.label}</span>
              <span class="text-xs text-muted-foreground">{choice.rate}</span>
            </label>
          {/each}
        </div>
      </fieldset>

      {#if enabled && policy.paid_selection_problem}
        <p class="text-sm text-destructive" data-testid="paid-models-problem">
          Paid models {policy.paid_selection_problem}.
        </p>
      {/if}
      {#if saveError}
        <Alert.Root variant="destructive"><Alert.Description>{saveError}</Alert.Description></Alert.Root>
      {/if}
    </Card.Content>
    <Card.Footer class="gap-3">
      <Button type="button" onclick={save} disabled={saving} data-testid="paid-models-save">
        {saving ? 'Saving…' : 'Save paid models'}
      </Button>
      {#if saved}<span class="text-sm text-muted-foreground">Saved.</span>{/if}
    </Card.Footer>
  </Card.Root>
{/if}
