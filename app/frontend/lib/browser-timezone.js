// Tells the house the browser's timezone when the signed-in person has none
// saved. Once per person per page load; the server never replaces a saved one.
const offered = new Set();

export function offerBrowserTimezone(user, { fetchImpl = globalThis.fetch, doc = globalThis.document } = {}) {
  if (!user?.id || user.timezone || offered.has(user.id)) return;
  const timezone = Intl.DateTimeFormat().resolvedOptions().timeZone;
  if (!timezone || timezone === 'UTC' || timezone === 'Etc/UTC') return;

  offered.add(user.id);
  fetchImpl('/user/browser_timezone', {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      Accept: 'application/json',
      'X-CSRF-Token': doc?.querySelector('meta[name="csrf-token"]')?.getAttribute('content') ?? '',
    },
    body: JSON.stringify({ timezone }),
  }).catch(() => {});
}
