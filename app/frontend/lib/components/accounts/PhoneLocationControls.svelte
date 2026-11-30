<script>
  // Owner-facing controls for one-off and live location sharing on a phone
  // card (eVwpdj). Native location capture and background streaming run inside
  // the phone app via phoneBridge; Stop / Clear works from any browser.
  import { router } from '@inertiajs/svelte';
  import { MapPin, Broadcast } from 'phosphor-svelte';
  import { Button } from '$lib/components/shadcn/button/index.js';
  import { sharePhoneLocationOnce, startPhoneLiveLocation, stopPhoneLiveLocation } from '$lib/phoneBridge.js';

  let {
    share = null,
    grantedNames = '',
    hasGranted = false,
    thisPhone = false,
    ownedByYou = false,
    manages = false,
    busy = false,
    onsend,
  } = $props();

  const DURATIONS = [
    { id: '1h', label: '1 hour' },
    { id: '4h', label: '4 hours' },
    { id: 'until_stopped', label: 'Until turned off' },
  ];

  let duration = $state('1h');
  let showDisclosure = $state(false);
  let nativeBusy = $state(false);
  let errorMsg = $state('');
  let stopStatusMsg = $state('');

  const isBusy = $derived(busy || nativeBusy);
  const isActive = $derived(Boolean(share?.active));

  $effect(() => {
    if (!isActive) {
      stopStatusMsg = '';
    }
  });

  function formatClock(iso) {
    if (!iso) return '';
    try {
      return new Date(iso).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
    } catch {
      return '';
    }
  }

  function formatAge(iso) {
    if (!iso) return '';
    const mins = Math.max(0, Math.round((Date.now() - new Date(iso).getTime()) / 60000));
    if (mins < 1) return 'just now';
    if (mins === 1) return '1m ago';
    if (mins < 60) return `${mins}m ago`;
    const hrs = Math.floor(mins / 60);
    return `${hrs}h ago`;
  }

  function friendlyError(err) {
    const msg = err?.message || String(err || '');
    if (/unknown method/i.test(msg)) {
      return 'Update the phone app to share location from this phone.';
    }
    return msg || 'Could not update location sharing.';
  }

  async function handleShareOnce() {
    errorMsg = '';
    stopStatusMsg = '';
    nativeBusy = true;
    try {
      await sharePhoneLocationOnce();
      router.reload({ only: ['devices'] });
    } catch (err) {
      errorMsg = friendlyError(err);
    } finally {
      nativeBusy = false;
    }
  }

  async function handleStartLive() {
    errorMsg = '';
    stopStatusMsg = '';
    nativeBusy = true;
    try {
      await startPhoneLiveLocation(duration);
      showDisclosure = false;
      router.reload({ only: ['devices'] });
    } catch (err) {
      errorMsg = friendlyError(err);
    } finally {
      nativeBusy = false;
    }
  }

  async function handleStop() {
    errorMsg = '';
    stopStatusMsg = '';
    const shareId = share?.share_id;
    if (!shareId) return;
    let serverCleared = null;
    if (thisPhone) {
      nativeBusy = true;
      try {
        const result = await stopPhoneLiveLocation(shareId);
        if (result && typeof result === 'object') {
          serverCleared = result.serverCleared !== false;
        }
      } catch {
        // Fall through to server-side stop so coordinates are always cleared.
      } finally {
        nativeBusy = false;
      }
    }
    if (serverCleared === false) {
      stopStatusMsg =
        "Stopped tracking on this phone, but the server couldn't be reached yet to clear your last fix. It will clear automatically once you're back online (or expire within 30 minutes).";
    }
    onsend({ control: 'phone_location', location_action: 'stop', share_id: shareId });
  }
</script>

<div class="mt-3 space-y-3" data-testid="phone-location-controls">
  {#if isActive}
    <div
      class="rounded-lg border border-emerald-200 bg-emerald-50/70 px-3 py-2.5 text-sm dark:border-emerald-900/60 dark:bg-emerald-950/30"
      data-testid="phone-location-active">
      <div class="flex flex-wrap items-center justify-between gap-2">
        <div class="min-w-0 flex-1">
          <p class="font-medium text-emerald-950 dark:text-emerald-100">
            {#if share.mode === 'live'}
              Sharing live location{grantedNames ? ` with ${grantedNames}` : ''}
            {:else}
              Shared{grantedNames ? ` with ${grantedNames}` : ''}
            {/if}
          </p>
          <p class="mt-0.5 text-xs text-emerald-900/80 dark:text-emerald-200/80">
            {#if share.expires_at}
              until {formatClock(share.expires_at)}
            {:else}
              until turned off
            {/if}
            {#if share.captured_at}
              · {share.mode === 'live' ? 'updated' : 'captured'} {formatAge(share.captured_at)}
            {:else}
              · waiting for first fix
            {/if}
          </p>
        </div>
        {#if ownedByYou || manages}
          <Button size="sm" variant="outline" disabled={isBusy} onclick={handleStop} data-testid="phone-location-stop">
            {share.mode === 'live' ? 'Stop sharing' : 'Clear now'}
          </Button>
        {/if}
      </div>
    </div>
  {/if}

  {#if ownedByYou && hasGranted}
    {#if thisPhone}
      <div class="space-y-3 rounded-lg border bg-muted/15 p-3">
        {#if !isActive || share.mode === 'once'}
          <div class="flex flex-wrap items-center justify-between gap-2">
            <div>
              <p class="text-sm font-medium">Share once</p>
              <p class="text-xs text-muted-foreground">Visible for 15 minutes — no background tracking.</p>
            </div>
            <Button
              size="sm"
              variant="outline"
              disabled={isBusy}
              onclick={handleShareOnce}
              data-testid="phone-location-share-once">
              <MapPin size={15} class="mr-1.5" />
              Share current location now
            </Button>
          </div>

          <div class="border-t pt-3">
            <p class="text-sm font-medium">Live location</p>
            <div class="mt-2 flex flex-wrap items-center gap-1.5" role="radiogroup" aria-label="Live location duration">
              {#each DURATIONS as opt (opt.id)}
                <button
                  type="button"
                  role="radio"
                  aria-checked={duration === opt.id}
                  disabled={isBusy}
                  onclick={() => (duration = opt.id)}
                  class={`rounded-full border px-2.5 py-1 text-xs font-medium transition ${
                    duration === opt.id
                      ? 'border-primary bg-primary text-primary-foreground'
                      : 'border-border bg-background text-foreground hover:bg-muted'
                  }`}>
                  {opt.label}
                </button>
              {/each}
            </div>

            {#if showDisclosure}
              <div
                class="mt-2.5 rounded-lg border bg-background p-3 text-xs text-muted-foreground"
                data-testid="phone-location-disclosure">
                <p>
                  Updates continue while the app is in the background or your screen is locked (Android shows a
                  persistent 'Sharing location' notification). Force-quitting the app stops updates. Allowed residents
                  only see your latest position and when it was taken — no trail is stored, and updates don't wake
                  residents.
                </p>
                <div class="mt-2.5 flex flex-wrap justify-end gap-2">
                  <Button size="sm" variant="ghost" disabled={isBusy} onclick={() => (showDisclosure = false)}>
                    Cancel
                  </Button>
                  <Button
                    size="sm"
                    disabled={isBusy}
                    onclick={handleStartLive}
                    data-testid="phone-location-confirm-live">
                    Continue & start live location
                  </Button>
                </div>
              </div>
            {:else}
              <div class="mt-2.5">
                <Button
                  size="sm"
                  disabled={isBusy}
                  onclick={() => (showDisclosure = true)}
                  data-testid="phone-location-start-live">
                  <Broadcast size={15} class="mr-1.5" />
                  Start live location
                </Button>
              </div>
            {/if}
          </div>
        {/if}
      </div>
    {:else if !isActive}
      <p class="text-xs text-muted-foreground" data-testid="phone-location-open-on-phone">
        Open the app on this phone to share your location now or start live location.
      </p>
    {/if}
  {/if}

  {#if stopStatusMsg}
    <p
      class="rounded-md border border-amber-200 bg-amber-50/80 px-2.5 py-2 text-xs text-amber-950 dark:border-amber-900/60 dark:bg-amber-950/30 dark:text-amber-100"
      role="status"
      data-testid="phone-location-stop-pending">
      {stopStatusMsg}
    </p>
  {/if}

  {#if errorMsg}
    <p class="text-xs text-destructive" role="alert" data-testid="phone-location-error">{errorMsg}</p>
  {/if}
</div>
