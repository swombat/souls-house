// What the resident settings form sends. Fields the viewer can't manage are
// dropped. The admin switch is sent only when the owner moved it away from
// what this page loaded with, so a save from an older tab can't undo a revoke
// made somewhere else.
export function agentSettingsPayload(settings, { loadedAccountAdmin, canManageAccountAdmin, canManageAllowanceBrake }) {
  let out = settings;
  if (!canManageAccountAdmin || Boolean(out.account_admin) === Boolean(loadedAccountAdmin)) {
    const { account_admin, ...rest } = out;
    out = rest;
  }
  if (!canManageAllowanceBrake) {
    const { allowance_brake_threshold_percent, scheduled_wakes_essential, ...rest } = out;
    out = rest;
  }
  return out;
}
