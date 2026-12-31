import { describe, expect, it } from 'vitest';
import { commitmentMarkLabel, shortDate } from './chat-display';

describe('commitmentMarkLabel', () => {
  it('names the resident and the time', () => {
    const label = commitmentMarkLabel({ due_at: '2026-11-09T08:30:00Z', resident_name: 'Lume', count: 1 }, 'en-GB');
    expect(label).toMatch(/^Lume will come back here /);
    expect(label).toMatch(/Nov/);
    expect(label).not.toMatch(/waiting/);
  });

  it('says how many when more than one is waiting', () => {
    expect(commitmentMarkLabel({ due_at: '2026-11-09T08:30:00Z', resident_name: 'Mira', count: 3 }, 'en-GB')).toMatch(
      /\(3 waiting\)$/
    );
  });

  it('is empty without a commitment', () => {
    expect(commitmentMarkLabel(null)).toBe('');
    expect(commitmentMarkLabel({ due_at: 'nonsense' })).toBe('');
  });
});

describe('shortDate', () => {
  const newYearsEve = new Date(2026, 11, 31, 12);
  const newYearsDay = new Date(2027, 0, 1, 12);

  it('leaves the year off while it is still that year', () => {
    expect(shortDate(new Date(2026, 11, 28, 9).toISOString(), newYearsEve)).toBe('Dec 28');
    expect(shortDate(new Date(2026, 0, 3, 9).toISOString(), newYearsEve)).toBe('Jan 3');
  });

  it('adds the year once the date is from another one', () => {
    expect(shortDate(new Date(2026, 11, 28, 9).toISOString(), newYearsDay)).toBe('Dec 28, 2026');
    expect(shortDate(new Date(2026, 0, 3, 9).toISOString(), newYearsDay)).toBe('Jan 3, 2026');
    expect(shortDate(new Date(2027, 0, 1, 9).toISOString(), newYearsDay)).toBe('Jan 1');
  });

  it('goes by the calendar year, not by how long ago it was', () => {
    const lastMinute = new Date(2026, 11, 31, 23, 59);
    expect(shortDate(lastMinute.toISOString(), new Date(2027, 0, 1, 0, 1))).toBe('Dec 31, 2026');
  });

  it('is empty for a missing or unreadable date', () => {
    expect(shortDate(null)).toBe('');
    expect(shortDate('not a date')).toBe('');
  });
});
