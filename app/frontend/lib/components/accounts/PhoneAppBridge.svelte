<script>
  // Runs only inside the native phone shell (mobile/) to coordinate code-free
  // installation enrolment and offer the post-enrolment photo-request prompt.
  import { page, router } from '@inertiajs/svelte';
  import { Button } from '$lib/components/shadcn/button/index.js';
  import { isPhoneApp, signOutPhoneApp, syncPhoneEnrollment } from '$lib/phoneBridge.js';

  let banner = $state(null); // null | 'enrolled' | 'removed'
  let busy = $state(false);
  let lastAccountKey = '';
  let wasSignedIn = false;

  const user = $derived($page.props?.user ?? null);
  const accountId = $derived($page.props?.account?.id ?? null);

  async function runEnrollment(id, readd = false) {
    busy = true;
    try {
      const result = await syncPhoneEnrollment({ accountId: id, readd });
      if (result.status === 'enrolled') {
        banner = 'enrolled';
      } else if (result.status === 'removed') {
        banner = 'removed';
      }
    } catch {
      // Native plugin rejected or offline; stay unobtrusive.
    } finally {
      busy = false;
    }
  }

  $effect(() => {
    if (!isPhoneApp()) return;
    if (!user) {
      if (wasSignedIn) {
        wasSignedIn = false;
        lastAccountKey = '';
        banner = null;
        signOutPhoneApp().catch(() => {});
      }
      return;
    }
    wasSignedIn = true;
    if (!accountId) return;
    const key = `${user.id}:${accountId}`;
    if (key === lastAccountKey) return;
    lastAccountKey = key;
    runEnrollment(accountId, false);
  });
</script>

{#if banner === 'enrolled' && accountId}
  <div
    class="shrink-0 border-b bg-muted/40 px-4 py-2.5 text-sm"
    data-testid="phone-enrolment-prompt">
    <div class="mx-auto flex max-w-4xl flex-wrap items-center justify-between gap-2">
      <span><strong>Let a resident ask you for photos?</strong> You decide each time whether to take and send one.</span>
      <div class="flex items-center gap-2">
        <Button size="sm" onclick={() => { banner = null; router.visit(`/accounts/${accountId}/computers`); }}>
          Choose resident and conversation
        </Button>
        <Button size="sm" variant="ghost" onclick={() => (banner = null)}>Not now</Button>
      </div>
    </div>
  </div>
{:else if banner === 'removed' && accountId}
  <div
    class="shrink-0 border-b bg-muted/40 px-4 py-2.5 text-sm"
    data-testid="phone-removed-prompt">
    <div class="mx-auto flex max-w-4xl flex-wrap items-center justify-between gap-2">
      <span>This phone was removed on Devices.</span>
      <div class="flex items-center gap-2">
        <Button size="sm" variant="outline" disabled={busy} onclick={() => runEnrollment(accountId, true)}>
          Add this phone again
        </Button>
        <Button size="sm" variant="ghost" onclick={() => (banner = null)}>Dismiss</Button>
      </div>
    </div>
  </div>
{/if}
