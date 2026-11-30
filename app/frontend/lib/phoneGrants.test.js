import { describe, expect, it } from 'vitest';
import { dormantFrom, isDirty, savePayload, tickedFrom } from './phoneGrants.js';

// Granted first and second; second was then deactivated, so only first and
// third are on the checklist.
const grants = [
  { resident_id: 'first', action: 'photo', dormant: false },
  { resident_id: 'second', action: 'photo', dormant: true },
];
const choices = [
  { id: 'first', name: 'First' },
  { id: 'third', name: 'Third' },
];

describe('phone grant checklist', () => {
  it('ticks only granted residents that are on the checklist', () => {
    expect(tickedFrom(grants, choices, 'photo')).toEqual(['first']);
    expect(dormantFrom(grants, 'photo').map((g) => g.resident_id)).toEqual(['second']);
  });

  it('an ordinary edit of one visible box never sends the deactivated resident', () => {
    const picked = [...tickedFrom(grants, choices, 'photo'), 'third'];
    expect(isDirty(grants, choices, 'photo', picked)).toBe(true);
    expect(savePayload(picked, choices)).toEqual(['first', 'third']);
  });

  it('is not dirty until a visible box changes', () => {
    expect(isDirty(grants, choices, 'photo', tickedFrom(grants, choices, 'photo'))).toBe(false);
  });
});
