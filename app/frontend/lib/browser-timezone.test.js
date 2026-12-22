import { afterEach, describe, expect, it, vi } from 'vitest';
import { offerBrowserTimezone } from './browser-timezone';

function browserIn(timeZone) {
  vi.spyOn(Intl.DateTimeFormat.prototype, 'resolvedOptions').mockReturnValue({ timeZone });
  return vi.fn(() => Promise.resolve());
}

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

  it('sends nothing when signed out, already set, or the browser only says UTC', () => {
    const fetchImpl = browserIn('Europe/Madrid');
    offerBrowserTimezone(null, { fetchImpl });
    offerBrowserTimezone({ id: 'b', timezone: 'London' }, { fetchImpl });
    vi.restoreAllMocks();
    const utcFetch = browserIn('UTC');
    offerBrowserTimezone({ id: 'c', timezone: null }, { fetchImpl: utcFetch });

    expect(fetchImpl).not.toHaveBeenCalled();
    expect(utcFetch).not.toHaveBeenCalled();
  });
});
