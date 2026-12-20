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
        own key. It can't make anyone an owner, change an owner, or touch billing. Role changes, invitations, connecting or
        disconnecting a service, and giving or removing a resident's access get a line in the conversation it names (one in
        this account, which may not be one you're in); every change, renames included, goes in the audit log. Only an owner
        can turn this on or off.
      </p>
    </div>
  </div>
</div>
