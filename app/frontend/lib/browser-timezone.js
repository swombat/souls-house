import { router } from '@inertiajs/svelte';
import { toast } from 'svelte-sonner';

// Tells the house the browser's timezone when the signed-in person has none
// saved. Once per person per page load; the server never replaces a saved one.
// When the house keeps it, the person is told, and the notice stays until they
// dismiss it or follow it to settings: a guess made on a trip must be seen.
const offered = new Set();
const PLACELESS = ['UTC', 'Etc/UTC', 'Etc/UCT', 'Etc/GMT', 'GMT'];

export function offerBrowserTimezone(
  user,
  { fetchImpl = globalThis.fetch, doc = globalThis.document, notify = toast, visit = (path) => router.visit(path) } = {}
) {
  if (!user?.id || user.timezone || offered.has(user.id)) return undefined;
  const timezone = Intl.DateTimeFormat().resolvedOptions().timeZone;
  if (!timezone || PLACELESS.includes(timezone)) return undefined;

  offered.add(user.id);
  return fetchImpl('/user/browser_timezone', {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      Accept: 'application/json',
      'X-CSRF-Token': doc?.querySelector('meta[name="csrf-token"]')?.getAttribute('content') ?? '',
    },
    body: JSON.stringify({ timezone }),
  })
    .then(async (response) => {
      if (response?.status !== 200) return;
      const saved = await response.json();
      if (!saved?.timezone) return;
      notify(`We've set your timezone to ${saved.label || saved.timezone}, from your browser.`, {
        description: 'Times here, in emails and from residents now use it.',
        duration: Infinity,
        closeButton: true,
        action: { label: 'Change', onClick: () => visit('/user/edit') },
      });
    })
    .catch(() => {});
}
