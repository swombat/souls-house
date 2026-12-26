import { beforeEach, describe, expect, it, vi } from 'vitest';
import { createPageLoader } from './page-loader';

vi.mock('$lib/logging', () => ({ error: vi.fn() }));

const HOME = 'https://souls.house/';
const PRICING = 'https://souls.house/pricing';
const unavailable = { default: 'unavailable' };

// One browser tab: sessionStorage and the address outlive a page load, the loader doesn't.
function createTab({ blockedStorage = false, plainPage = false } = {}) {
  const notes = new Map();
  const tab = {
    location: { href: HOME, reload: vi.fn(), assign: vi.fn() },
    document: { getElementById: (id) => (plainPage && id === 'plain-page' ? {} : null) },
  };
  Object.defineProperty(tab, 'sessionStorage', {
    get() {
      if (blockedStorage) throw new Error('SecurityError');
      return {
        getItem: (key) => notes.get(key) ?? null,
        setItem: (key, value) => notes.set(key, value),
        removeItem: (key) => notes.delete(key),
      };
    },
  });
  return tab;
}

function openDocument(tab, pages) {
  const listeners = {};
  let onResponse;
  const load = createPageLoader(
    Object.fromEntries(Object.entries(pages).map(([name, file]) => [`../pages/${name}.svelte`, file])),
    {
      unavailable,
      win: tab,
      inertia: { on: (name, listener) => (listeners[name] = listener) },
      http: { interceptors: { response: { use: (listener) => (onResponse = listener) } } },
    }
  );
  return {
    load,
    respond: (responseURL, headers = { 'x-inertia': 'true' }) => onResponse({ headers, request: { responseURL } }),
    visit: (name, { async = false } = {}) => listeners[name]({ detail: { visit: { async } } }),
  };
}

const gone = () => Promise.reject(new TypeError('Failed to fetch dynamically imported module'));

describe('page loader', () => {
  let tab;
  beforeEach(() => (tab = createTab()));

  it('returns the page file', async () => {
    const page = { default: 'pricing' };
    expect(await openDocument(tab, { pricing: async () => page }).load('pricing')).toBe(page);
    expect(tab.location.reload).not.toHaveBeenCalled();
  });

  it('loads the page being opened from the server when its file is gone', async () => {
    const document = openDocument(tab, { pricing: gone });
    document.visit('start');
    document.respond(PRICING);

    // Rejecting matters: a pending promise would block every later Inertia response.
    await expect(document.load('pricing')).rejects.toThrow('Failed to fetch');
    expect(tab.location.assign).toHaveBeenCalledExactlyOnceWith(PRICING);
    expect(tab.location.reload).not.toHaveBeenCalled();
  });

  it('is not misled by a refresh of the page on screen, or by a visit that has finished', async () => {
    const document = openDocument(tab, { pricing: gone, contact: gone });
    document.respond(PRICING);
    document.respond(HOME);
    document.visit('finish', { async: true });
    await expect(document.load('pricing')).rejects.toThrow();
    expect(tab.location.assign).toHaveBeenCalledExactlyOnceWith(PRICING);

    // Back: the browser has already changed the address and no request is made.
    document.visit('finish');
    await expect(document.load('contact')).rejects.toThrow();
    expect(tab.location.reload).toHaveBeenCalledOnce();
  });

  it('says so instead of reloading again when the full load did not help', async () => {
    await expect(openDocument(tab, { pricing: gone }).load('pricing')).rejects.toThrow();
    expect(tab.location.reload).toHaveBeenCalledOnce();

    for (let attempt = 0; attempt < 3; attempt += 1) {
      expect(await openDocument(tab, { pricing: gone }).load('pricing')).toBe(unavailable);
    }
    expect(tab.location.reload).toHaveBeenCalledOnce();
  });

  it('can recover again after the page has loaded once', async () => {
    await expect(openDocument(tab, { pricing: gone }).load('pricing')).rejects.toThrow();
    await openDocument(tab, { pricing: async () => ({}) }).load('pricing');
    await expect(openDocument(tab, { pricing: gone }).load('pricing')).rejects.toThrow();
    expect(tab.location.reload).toHaveBeenCalledTimes(2);
  });

  it('never reloads when the tab cannot remember that it did', async () => {
    tab = createTab({ blockedStorage: true });
    expect(await openDocument(tab, { pricing: gone }).load('pricing')).toBe(unavailable);
    expect(tab.location.reload).not.toHaveBeenCalled();
  });

  it('leaves the plain HTML text readable after a failed retry', async () => {
    tab = createTab({ plainPage: true });
    await expect(openDocument(tab, { pricing: gone }).load('pricing')).rejects.toThrow();
    await expect(openDocument(tab, { pricing: gone }).load('pricing')).rejects.toThrow();
    expect(tab.location.reload).toHaveBeenCalledOnce();
  });

  it('does not reload for a page that does not exist in this release', async () => {
    await expect(openDocument(tab, {}).load('nope')).rejects.toThrow("Missing Inertia page component: 'nope.svelte'");
    expect(tab.location.reload).not.toHaveBeenCalled();
  });
});
