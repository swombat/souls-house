<script>
  import { router } from '@inertiajs/svelte';
  import { CaretDown, Check } from 'phosphor-svelte';
  import { accountChatsPath } from '@/routes';
  import ReplyAttentionBadge from './ReplyAttentionBadge.svelte';
  import ExpiredSubscriptionsBadge from './ExpiredSubscriptionsBadge.svelte';

  // Wraps the account name beside the logo. On a computer, resting the mouse on
  // it shows the other accounts you belong to, no click needed. The name itself
  // stays a link to this account's chats; the caret beside it opens the same list
  // with a tap, for phones and the app, where there is no hover.
  let { currentAccount, accounts = [], replyAttention = {}, expiredSubscriptions = {}, children } = $props();

  const CLOSE_DELAY_MS = 200;
  let open = $state(false);
  // Opened by a tap or a click on the caret: leaving with the mouse does not close it.
  let pinned = $state(false);
  let closeTimer = null;
  let container;

  const switchable = $derived(accounts.length > 1);

  function cancelClose() {
    clearTimeout(closeTimer);
    closeTimer = null;
  }

  function show(event) {
    if (!switchable || event.pointerType !== 'mouse') return;
    cancelClose();
    open = true;
  }

  function hide(event) {
    if (event.pointerType !== 'mouse' || pinned) return;
    cancelClose();
    closeTimer = setTimeout(() => (open = false), CLOSE_DELAY_MS);
  }

  function closeNow() {
    cancelClose();
    open = false;
    pinned = false;
  }

  function toggle(event) {
    cancelClose();
    // The mouse already opened it by resting there; a click keeps it open.
    if (open && !pinned && event.pointerType === 'mouse') {
      pinned = true;
      return;
    }
    open = !open;
    pinned = open;
  }

  function closeIfOutside(event) {
    if (open && container && !container.contains(event.target)) closeNow();
  }

  // Plain anchors so middle-click and cmd-click still open a new tab; an ordinary
  // click goes through the router like the rest of the navbar.
  function visit(event, href) {
    closeNow();
    if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    event.preventDefault();
    router.visit(href);
  }

  $effect(() => () => clearTimeout(closeTimer));
</script>

<svelte:window onkeydown={(event) => event.key === 'Escape' && closeNow()} onpointerdown={closeIfOutside} />

<div
  bind:this={container}
  class="relative flex min-w-0 items-center gap-0.5"
  role="presentation"
  data-testid="nav-account-switcher"
  onpointerenter={show}
  onpointerleave={hide}>
  {@render children()}
  {#if switchable}
    <button
      type="button"
      onclick={toggle}
      aria-label="Switch account"
      aria-expanded={open}
      aria-haspopup="true"
      data-testid="nav-account-switcher-toggle"
      class="-my-2 shrink-0 rounded p-2 text-muted-foreground hover:text-foreground focus-visible:outline focus-visible:outline-2 md:p-1">
      <CaretDown size={14} weight="bold" class="transition-transform {open ? 'rotate-180' : ''}" />
    </button>
  {/if}
  {#if open && switchable}
    <!-- pt-2 bridges the gap under the name so the pointer can travel into the list without it closing. -->
    <div class="absolute left-0 top-full z-50 pt-2" data-testid="nav-account-switcher-panel">
      <div
        class="max-h-[calc(100dvh-5rem)] w-64 max-w-[80vw] overflow-y-auto overscroll-contain rounded-md border bg-popover p-1 text-popover-foreground shadow-md">
        <div class="px-2 py-1.5 text-xs text-muted-foreground">Switch account</div>
        {#each accounts as account (account.id)}
          {@const current = account.id === currentAccount?.id}
          <a
            href={accountChatsPath(account.id)}
            onclick={(event) => visit(event, accountChatsPath(account.id))}
            aria-current={current ? 'page' : undefined}
            class="flex items-center gap-2 rounded-sm px-2 py-1.5 text-sm outline-none hover:bg-accent hover:text-accent-foreground focus-visible:bg-accent {current
              ? 'font-semibold'
              : ''}">
            <Check class="size-4 shrink-0 {current ? 'opacity-100' : 'opacity-0'}" />
            <span class="min-w-0 truncate">{account.name}</span>
            <span class="ml-auto flex shrink-0 gap-1">
              <ReplyAttentionBadge count={replyAttention.accounts?.[account.id]} />
              <ExpiredSubscriptionsBadge count={expiredSubscriptions.accounts?.[account.id]} />
            </span>
          </a>
        {/each}
      </div>
    </div>
  {/if}
</div>
