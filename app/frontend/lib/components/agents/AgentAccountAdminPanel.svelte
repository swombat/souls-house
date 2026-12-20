<script>
  // Owner-only: let this resident act as an admin of its own account with its
  // own key. The server drops the field for anyone else (AgentSettingsParams).
  let { enabled = $bindable(false), agentName = 'This resident' } = $props();
</script>

<div class="space-y-3" data-testid="account-admin-panel">
  <div class="flex items-start gap-3 rounded border bg-muted/30 p-4">
    <input
      id="account_admin"
      type="checkbox"
      class="mt-1"
      checked={enabled}
      onchange={(event) => (enabled = event.currentTarget.checked)} />
    <div class="space-y-1">
      <label for="account_admin" class="text-sm font-medium">Admin in this account</label>
      <p class="text-sm text-muted-foreground">
        {agentName} can invite people, move them between member and admin, and manage the account's integrations, with its
        own key. It can't make anyone an owner, change an owner, or touch billing. Each change it makes is posted in the
        conversation where it was asked. Only an owner can turn this on or off.
      </p>
    </div>
  </div>
</div>
