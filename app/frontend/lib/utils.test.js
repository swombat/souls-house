import { afterEach, describe, expect, it, vi } from 'vitest';
import { formatDate, sinceLabel, yearUnlessCurrent } from './utils';

describe('yearUnlessCurrent', () => {
  it('asks for no year within the current year and for one outside it', () => {
    const now = new Date(2027, 0, 1, 12);
    expect(yearUnlessCurrent(new Date(2027, 0, 1, 9), now)).toEqual({});
    expect(yearUnlessCurrent(new Date(2026, 11, 31, 9), now)).toEqual({ year: 'numeric' });
    expect(yearUnlessCurrent(new Date(2028, 0, 1, 9), now)).toEqual({ year: 'numeric' });
  });
});

describe('sinceLabel', () => {
  const now = new Date(2027, 0, 1, 12);

  it('gives the time alone for today and nothing for no date', () => {
    expect(sinceLabel(null, now)).toBe('');
    expect(sinceLabel(new Date(2027, 0, 1, 9).toISOString(), now)).not.toMatch(/Jan|2027/);
  });

  it('adds the day for another day, and the year only for another year', () => {
    const lastNight = sinceLabel(new Date(2026, 11, 31, 23).toISOString(), now);
    expect(lastNight).toMatch(/Dec/);
    expect(lastNight).toMatch(/2026/);
    const later = sinceLabel(new Date(2027, 0, 1, 9).toISOString(), new Date(2027, 0, 3, 12));
    expect(later).toMatch(/Jan/);
    expect(later).not.toMatch(/2027/);
  });
});

describe('formatDate', () => {
  afterEach(() => vi.useRealTimers());

  it('names the year for a date from another year, and not for this one', () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date(2027, 0, 5, 12));
    expect(formatDate(new Date(2027, 0, 5, 9))).toBe('Today');
    expect(formatDate(new Date(2027, 0, 4, 9))).toBe('Yesterday');
    expect(formatDate(new Date(2027, 0, 2, 9))).not.toMatch(/2027/);
    expect(formatDate(new Date(2026, 11, 28, 9))).toMatch(/2026/);
  });
});
