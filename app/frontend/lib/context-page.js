// The arithmetic behind /context, kept beside the page so the page can't say
// something the runtime doesn't do. Each function mirrors one piece of code:
//   compactionLimits  → Chaos, sys/kern/kern/src/chaos/session/tokens.rs
//   sessionDecision   → agent-runtime/trigger_shim.py, session_policy_roll_reason
// If either changes, the tests in context-page.test.js name what to re-read.

export const DEFAULT_POLICY = { idleMinutes: 45, maxAgeMinutes: 240, contextBudgetTokens: 300_000 };
export const CONFIGURED_COMPACTION_LIMIT = 400_000;
const EFFECTIVE_WINDOW_PERCENT = 95;
const DISTILLATION_RESERVE = 20_000;

// For a model window: when compaction runs by itself, when the warning is due,
// how far one deferral can go, and whether the warning can fire at all.
export function compactionLimits(rawWindow, configuredLimit = CONFIGURED_COMPACTION_LIMIT) {
  const effective = Math.floor((rawWindow * EFFECTIVE_WINDOW_PERCENT) / 100);
  const limit = Math.min(configuredLimit, Math.floor((rawWindow * 9) / 10));
  const reserve = Math.min(Math.max(effective - limit, 1), Math.max(Math.floor(limit / 4), 1));
  const windowCeiling = Math.min(Math.floor((rawWindow * 9) / 10), effective - DISTILLATION_RESERVE);
  const deferralCeiling = Math.min(windowCeiling, limit + reserve);
  const warnAt = limit - reserve;
  return {
    limit,
    warnAt,
    deferralCeiling,
    // The warning is only sent while the session is still under the deferral ceiling.
    warningFires: warnAt < deferralCeiling,
    deferralAdds: Math.max(deferralCeiling - limit, 0),
  };
}

// What the house decides when a message arrives for a resident with a session.
// Checks run in this order, and the first that trips wins.
export function sessionDecision({ idleMinutes, ageMinutes, contextTokens }, policy = DEFAULT_POLICY) {
  if (policy.idleMinutes && idleMinutes > policy.idleMinutes) return { fresh: true, reason: 'idle' };
  if (policy.maxAgeMinutes && ageMinutes > policy.maxAgeMinutes) return { fresh: true, reason: 'age' };
  if (policy.contextBudgetTokens && contextTokens != null && contextTokens > policy.contextBudgetTokens) {
    return { fresh: true, reason: 'size' };
  }
  return { fresh: false, reason: null };
}

// "25 minutes", "1 hour 30 minutes", "1 day".
export function gapLabel(minutes) {
  if (minutes >= 1440) return minutes === 1440 ? '1 day' : `${Math.round(minutes / 1440)} days`;
  const hours = Math.floor(minutes / 60);
  const rest = minutes % 60;
  const h = hours ? `${hours} hour${hours === 1 ? '' : 's'}` : '';
  const m = rest ? `${rest} minute${rest === 1 ? '' : 's'}` : '';
  return [h, m].filter(Boolean).join(' ');
}

export function thousands(tokens) {
  return `${Math.round(tokens / 1000)}k`;
}
