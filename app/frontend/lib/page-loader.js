import { router } from '@inertiajs/svelte';
import axios from 'axios';
import * as logging from '$lib/logging';

// Every page is its own file, fetched when the page is first opened, and a deploy removes the
// previous release's files. Inertia's version check usually reloads a stale tab before it asks
// for one, but the check can pass just before the deploy lands. So when a page's file can't be
// loaded, load the whole page from the server once: that brings the current release with it.
//
// Once, because if the file is still missing after that, reloading again would never end. The
// page's name is noted in sessionStorage before the full load and cleared when the page loads;
// finding it there means the full load didn't help, and `unavailable` is shown instead.
const NOTE = 'page-load-retried';

export function createPageLoader(
  pages,
  { unavailable, inertia = router, http = axios, win = window, storage = () => win.sessionStorage } = {}
) {
  // Where the visit in progress ended up, after any redirect. Inertia changes the address only
  // once the page has loaded, so until then `location` is still the page being left.
  let arrivingAt = null;

  const here = () => win.location.href.split('#')[0];

  http.interceptors.response.use((response) => {
    // A refresh of the page on screen answers from the address already here.
    const url = response.request?.responseURL;
    if (response.headers?.['x-inertia'] && url && url !== here()) arrivingAt = url;
    return response;
  });
  const forget = (event) => {
    if (!event.detail.visit.async) arrivingAt = null;
  };
  inertia.on('start', forget);
  inertia.on('finish', forget);

  function readNote() {
    try {
      return storage().getItem(NOTE);
    } catch {
      return null;
    }
  }

  // False when the note can't be kept, and then a full load could repeat forever.
  function writeNote(name) {
    try {
      storage().setItem(NOTE, name);
      return storage().getItem(NOTE) === name;
    } catch {
      return false;
    }
  }

  function clearNote(name) {
    try {
      if (storage().getItem(NOTE) === name) storage().removeItem(NOTE);
    } catch {
      // Nothing was kept, so there is nothing to clear.
    }
  }

  function loadFromServer() {
    if (arrivingAt) win.location.assign(arrivingAt);
    else win.location.reload();
  }

  return async function loadPage(name) {
    const load = pages[`../pages/${name}.svelte`];
    if (!load) throw new Error(`Missing Inertia page component: '${name}.svelte'`);

    try {
      const page = await load();
      clearNote(name);
      return page;
    } catch (error) {
      logging.error(`Could not load the page file for '${name}'`, error);
      if (readNote() !== name && writeNote(name)) {
        loadFromServer();
        // The browser is leaving. Inertia handles responses one at a time, so a promise left
        // pending would block every later one if the person chooses to stay (a voice note
        // recording asks before unloading).
        throw error;
      }
      // The public pages carry their text in plain HTML until a page mounts; leave it readable.
      if (win.document.getElementById('plain-page')) throw error;
      return unavailable;
    }
  };
}
