import { tick } from 'svelte';
import { nameArrival, NAME_SPEAKERS_PARAM } from '$lib/field-recordings';

// Arriving at a recording from the Field list's "to name" badge (?name=1):
// go to Speakers and, when the recording has one person in it and they're
// unnamed, open their picker. Once: the param leaves the URL straight away,
// and the page clears the picker key as soon as it opens, so a refresh of the
// recording (or closing the picker to listen first) never brings it back.
// `groups` is a getter: the page's speaker groups, read after the DOM settles.
export async function arriveToName({ ready, groups, open }) {
  const url = new URL(window.location.href);
  if (url.searchParams.get(NAME_SPEAKERS_PARAM) !== '1') return;
  url.searchParams.delete(NAME_SPEAKERS_PARAM);
  window.history.replaceState(window.history.state, '', url.pathname + url.search + url.hash);
  if (!ready) return;
  await tick();
  const section = document.getElementById('speakers');
  // Instantly, not smoothly: the picker anchors to its button, which has
  // to be where it will stay before the popover measures it.
  section?.scrollIntoView({ block: 'start' });
  const current = groups();
  const arrival = nameArrival(current);
  if (arrival.kind === 'none') return;
  const index = current.findIndex((group) => group.key === arrival.key);
  requestAnimationFrame(() =>
    requestAnimationFrame(() => {
      if (arrival.kind === 'open') return open(arrival.key);
      // On a phone the grid is one column: named cards above can push this
      // one below the fold, so bring it in before focusing it.
      const chip = section
        ?.querySelectorAll('[data-testid="speaker-card"]')
        [index]?.querySelector('[data-testid="speaker-chip"]');
      chip?.scrollIntoView({ block: 'nearest' });
      chip?.focus({ preventScroll: true });
    })
  );
}
