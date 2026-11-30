// The phone card's checklist for one action (eVwpdj, #1222). The owner ticks
// from the active residents (`choices`). A grant held by a resident who is
// no longer active is "dormant": it isn't on the checklist, a Save never
// sends it, and it is turned off on its own (Mira, #1222 review).

export function tickedFrom(grants, choices, action) {
  const tickable = new Set(choices.map((r) => r.id));
  return grants.filter((g) => g.action === action && tickable.has(g.resident_id)).map((g) => g.resident_id);
}

export function dormantFrom(grants, action) {
  return grants.filter((g) => g.action === action && g.dormant);
}

// What Save sends: only residents that are on the checklist.
export function savePayload(picked, choices) {
  const tickable = new Set(choices.map((r) => r.id));
  return [...new Set(picked)].filter((id) => tickable.has(id));
}

export function isDirty(grants, choices, action, picked) {
  const before = tickedFrom(grants, choices, action).sort().join(',');
  const after = savePayload(picked, choices).sort().join(',');
  return before !== after;
}
