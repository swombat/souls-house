import { clsx } from 'clsx';
import { twMerge } from 'tailwind-merge';

export function cn(...inputs) {
  return twMerge(clsx(inputs));
}

export function formatTime(dateString) {
  return new Date(dateString).toLocaleTimeString(undefined, {
    hour: '2-digit',
    minute: '2-digit',
    hour12: true,
  });
}

export function formatDateTime(dateString, dateOnly = false) {
  if (!dateString) return '';

  const date = dateString instanceof Date ? dateString : new Date(dateString);
  if (Number.isNaN(date)) return '';

  return date.toLocaleString(undefined, {
    month: 'short',
    day: 'numeric',
    year: 'numeric',
    hour: dateOnly ? undefined : '2-digit',
    minute: dateOnly ? undefined : '2-digit',
    hour12: true,
  });
}

// One rule for every date the house shows without a time of year to anchor it:
// no year while it is this year, the year once it isn't. Spread it into the
// options of toLocaleDateString / toLocaleString.
export function yearUnlessCurrent(date, now = new Date()) {
  return date.getFullYear() === now.getFullYear() ? {} : { year: 'numeric' };
}

// When something began, in the reader's own clock: the time alone today,
// with the day before it otherwise, and the year when it isn't this one.
export function sinceLabel(iso, now = new Date()) {
  if (!iso) return '';
  const since = new Date(iso);
  const time = since.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
  if (since.toDateString() === now.toDateString()) return time;
  return `${since.toLocaleDateString([], { day: 'numeric', month: 'short', ...yearUnlessCurrent(since, now) })} ${time}`;
}

export function formatDate(value) {
  if (!value) return '';

  const date = value instanceof Date ? value : new Date(value);
  if (Number.isNaN(date)) return '';

  const today = new Date();
  const yesterday = new Date(today);
  yesterday.setDate(yesterday.getDate() - 1);

  if (date.toDateString() === today.toDateString()) {
    return 'Today';
  } else if (date.toDateString() === yesterday.toDateString()) {
    return 'Yesterday';
  } else {
    return date.toLocaleDateString(undefined, {
      month: 'short',
      day: 'numeric',
      ...yearUnlessCurrent(date, today),
    });
  }
}
