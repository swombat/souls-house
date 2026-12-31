import { describe, expect, it } from 'vitest';
import { compactionLimits, sessionDecision, gapLabel, DEFAULT_POLICY } from './context-page';

describe('compactionLimits', () => {
  it('gives a 1M-window model the warning at 300k, compaction at 400k and one deferral to 500k', () => {
    expect(compactionLimits(1_000_000)).toEqual({
      limit: 400_000,
      warnAt: 300_000,
      deferralCeiling: 500_000,
      warningFires: true,
      deferralAdds: 100_000,
    });
  });

  it('never warns a 200k-window model, which is what the page admits', () => {
    const limits = compactionLimits(200_000);
    expect(limits.limit).toBe(180_000);
    expect(limits.warningFires).toBe(false);
    expect(compactionLimits(128_000).warningFires).toBe(false);
  });

  it('warns a 256k or 400k model but gives its deferral nothing', () => {
    expect(compactionLimits(256_000)).toMatchObject({ warnAt: 217_600, warningFires: true, deferralAdds: 0 });
    expect(compactionLimits(400_000)).toMatchObject({ warnAt: 340_000, warningFires: true, deferralAdds: 0 });
  });
});

describe('sessionDecision', () => {
  const young = { idleMinutes: 5, ageMinutes: 15, contextTokens: 80_000 };

  it('resumes a young, small, recently used session', () => {
    expect(sessionDecision(young)).toEqual({ fresh: false, reason: null });
  });

  it('resumes at exactly 45 minutes and starts fresh just past it', () => {
    expect(sessionDecision({ ...young, idleMinutes: 45, ageMinutes: 55 }).fresh).toBe(false);
    expect(sessionDecision({ ...young, idleMinutes: 46, ageMinutes: 56 })).toEqual({ fresh: true, reason: 'idle' });
  });

  it('starts fresh on age although the session was used minutes ago', () => {
    expect(sessionDecision({ ...young, idleMinutes: 25, ageMinutes: 245 })).toEqual({ fresh: true, reason: 'age' });
  });

  it('starts fresh on size five minutes after a 310k turn', () => {
    expect(sessionDecision({ ...young, contextTokens: 310_000 })).toEqual({ fresh: true, reason: 'size' });
  });

  it('names idle first when several limits are passed', () => {
    expect(sessionDecision({ idleMinutes: 600, ageMinutes: 900, contextTokens: 310_000 }).reason).toBe('idle');
  });

  it('skips a check that is switched off or cannot be measured', () => {
    expect(
      sessionDecision(
        { ...young, idleMinutes: 600, ageMinutes: 610 },
        { ...DEFAULT_POLICY, idleMinutes: 0, maxAgeMinutes: 0 }
      ).fresh
    ).toBe(false);
    expect(sessionDecision({ ...young, contextTokens: null }).fresh).toBe(false);
  });
});

describe('gapLabel', () => {
  it('reads as a person would say it', () => {
    expect(gapLabel(5)).toBe('5 minutes');
    expect(gapLabel(60)).toBe('1 hour');
    expect(gapLabel(90)).toBe('1 hour 30 minutes');
    expect(gapLabel(1440)).toBe('1 day');
  });
});
