import { describe, it, expect } from 'vitest';
import {
  formatBytes,
  formatUsd,
  periodChange,
  stackTotals,
  linePoints,
  lastValue,
  weeklyDelta,
  timeAgo,
  shortDate,
  shortDateTime,
} from './format.js';

describe('dashboard formatting', () => {
  it('formats bytes in binary units', () => {
    expect(formatBytes(0)).toBe('0 B');
    expect(formatBytes(1536)).toBe('1.5 KB');
    expect(formatBytes(5 * 1024 ** 3)).toBe('5.0 GB');
    expect(formatBytes(null)).toBe('—');
  });

  it('keeps cents only for small dollar amounts', () => {
    expect(formatUsd(3.456)).toBe('$3.46');
    expect(formatUsd(1234.5)).toBe('$1,235');
  });

  it('describes week-on-week change', () => {
    expect(periodChange(5, 3)).toEqual({ label: '+2 vs last week', direction: 'up' });
    expect(periodChange(3, 5).direction).toBe('down');
    expect(periodChange(4, 4).direction).toBe('flat');
    expect(periodChange(4, null)).toBeNull();
    expect(weeklyDelta(0)).toBeNull();
  });

  it('stacks series by day', () => {
    expect(stackTotals({ a: [1, 2], b: [3, 4] }, ['a', 'b'])).toEqual([4, 6]);
  });

  it('breaks lines at missing values', () => {
    const segments = linePoints([1, null, 3, 4], 100, 10, { pad: 0 });
    expect(segments).toHaveLength(2);
    expect(segments[0]).toHaveLength(1);
    expect(segments[1]).toHaveLength(2);
    expect(linePoints([null, null], 100, 10)).toEqual([]);
  });

  it('finds the last present value', () => {
    expect(lastValue([1, 2, null])).toBe(2);
    expect(lastValue([null])).toBeNull();
  });

  it('ages a timestamp against the dashboard clock', () => {
    const now = '2026-10-25T12:00:00Z';
    expect(timeAgo(null, now)).toBeNull();
    expect(timeAgo('2026-10-25T11:59:50Z', now)).toBe('just now');
    expect(timeAgo('2026-10-25T11:15:00Z', now)).toBe('45m ago');
    expect(timeAgo('2026-10-24T12:00:00Z', now)).toBe('24h ago');
    expect(timeAgo('2026-10-20T12:00:00Z', now)).toBe('5d ago');
  });
});

describe('dates across a new year', () => {
  const newYearsEve = new Date('2026-12-31T12:00:00Z');
  const newYearsDay = new Date('2027-01-01T12:00:00Z');

  it('shortDate names the year only for days outside the current one', () => {
    expect(shortDate('2026-12-28', newYearsEve)).toBe('28 Dec');
    expect(shortDate('2026-12-28', newYearsDay)).toBe('28 Dec 2026');
    expect(shortDate('2027-01-01', newYearsDay)).toBe('1 Jan');
  });

  // Date-times are shown in the reader's own clock, so this test builds its
  // clocks and its sample locally; the chart days above stay in UTC.
  it("shortDateTime does the same, in the reader's calendar", () => {
    const sample = new Date(2026, 11, 28, 12).toISOString();
    expect(shortDateTime(sample, new Date(2026, 11, 31, 12))).not.toMatch(/2026/);
    expect(shortDateTime(sample, new Date(2027, 0, 1, 12))).toMatch(/28 Dec 2026/);
    expect(shortDateTime(null)).toBe('?');
  });
});
