import { afterEach, describe, expect, it, vi } from 'vitest';

vi.mock('@inertiajs/svelte', () => ({ router: { visit: vi.fn() } }));
vi.mock('svelte-sonner', () => ({ toast: vi.fn() }));

import { offerBrowserTimezone } from './browser-timezone';

function browserIn(timeZone, response = { status: 204 }) {
  vi.spyOn(Intl.DateTimeFormat.prototype, 'resolvedOptions').mockReturnValue({ timeZone });
  return vi.fn(() => Promise.resolve(response));
}

const kept = (body) => ({ status: 200, json: () => Promise.resolve(body) });

describe('offerBrowserTimezone', () => {
  afterEach(() => vi.restoreAllMocks());

  it('sends the zone once for a person with none saved', () => {
    const fetchImpl = browserIn('Europe/Madrid');
    offerBrowserTimezone({ id: 'a', timezone: null }, { fetchImpl });
    offerBrowserTimezone({ id: 'a', timezone: null }, { fetchImpl });

    expect(fetchImpl).toHaveBeenCalledTimes(1);
    expect(fetchImpl.mock.calls[0][0]).toBe('/user/browser_timezone');
    expect(JSON.parse(fetchImpl.mock.calls[0][1].body)).toEqual({ timezone: 'Europe/Madrid' });
  });

  it('sends nothing when signed out, already set, or the browser names no place', () => {
    const fetchImpl = browserIn('Europe/Madrid');
    offerBrowserTimezone(null, { fetchImpl });
    offerBrowserTimezone({ id: 'b', timezone: 'London' }, { fetchImpl });
    expect(fetchImpl).not.toHaveBeenCalled();

    ['UTC', 'Etc/UTC', 'GMT', 'Etc/GMT'].forEach((zone, index) => {
      vi.restoreAllMocks();
      const placeless = browserIn(zone);
      offerBrowserTimezone({ id: `c${index}`, timezone: null }, { fetchImpl: placeless });
      expect(placeless).not.toHaveBeenCalled();
    });
  });

  it('tells the person which zone the house kept, and stays until dismissed, with a way to change it', async () => {
    const fetchImpl = browserIn('Europe/Oslo', kept({ timezone: 'Berlin', label: '(GMT+01:00) Berlin' }));
    const notify = vi.fn();
    const visit = vi.fn();
    await offerBrowserTimezone({ id: 'd', timezone: null }, { fetchImpl, notify, visit });

    expect(notify).toHaveBeenCalledTimes(1);
    const [message, options] = notify.mock.calls[0];
    expect(message).toContain('(GMT+01:00) Berlin');
    expect(options.duration).toBe(Infinity);
    expect(options.closeButton).toBe(true);
    expect(options.action.label).toBe('Change');
    options.action.onClick();
    expect(visit).toHaveBeenCalledWith('/user/edit');
  });

  it('says nothing when the house kept nothing', async () => {
    const notify = vi.fn();
    await offerBrowserTimezone({ id: 'e', timezone: null }, { fetchImpl: browserIn('Asia/Beirut'), notify });
    await offerBrowserTimezone(
      { id: 'f', timezone: null },
      { fetchImpl: vi.fn(() => Promise.reject(new Error('offline'))), notify }
    );

    expect(notify).not.toHaveBeenCalled();
  });
});
