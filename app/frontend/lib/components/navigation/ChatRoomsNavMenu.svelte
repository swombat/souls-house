<script>
  import { page, router } from '@inertiajs/svelte';
  import { CaretDown } from 'phosphor-svelte';
  import * as DropdownMenu from '$lib/components/shadcn/dropdown-menu/index.js';
  import { buttonVariants } from '$lib/components/shadcn/button/index.js';
  import { cn } from '$lib/utils.js';
  import RoomWorkingSpinner from '$lib/components/chat/RoomWorkingSpinner.svelte';
  import RoomChatCount from '$lib/components/chat/RoomChatCount.svelte';
  import { shownViews, quietRoomIds, quietRoomsLabel, visitRoom, waitingIn, workingIn, chatsIn, ALL } from '$lib/rooms';

  // The navbar's Chats entry once an account has rooms. Activity elsewhere is
  // shown inside the menu only, never on the closed trigger.
  let { accountId, label = 'Chats' } = $props();

  const rooms = $derived($page.props.rooms || []);
  const mainName = $derived($page.props.main_room_name);
  const current = $derived($page.props.current_room || 'main');
  const attention = $derived($page.props.reply_attention);
  const activity = $derived($page.props.room_activity);
  const counts = $derived($page.props.room_chat_counts);
  const flags = $derived({ attention, pins: $page.props.room_pins, current });
  const options = $derived(shownViews(rooms, mainName, flags));
  const quietCount = $derived(quietRoomIds(rooms, flags).length);
</script>

<DropdownMenu.Root>
  <DropdownMenu.Trigger
    data-testid="nav-chat-rooms"
    class={cn(buttonVariants({ variant: 'ghost' }), 'rounded-full text-muted-foreground gap-1')}>
    {label}
    <CaretDown size={12} />
  </DropdownMenu.Trigger>
  <DropdownMenu.Content align="start" class="w-52">
    {#each options as option (option.id)}
      {@const waiting = option.id === ALL ? 0 : waitingIn(option.id, attention)}
      {@const working = workingIn(option.id, activity)}
      {#if option.id === ALL}
        <DropdownMenu.Separator />
      {/if}
      <DropdownMenu.Item onclick={() => visitRoom(accountId, option.id)} class="justify-between gap-3">
        <span class="flex min-w-0 items-center gap-2">
          <span class="truncate {option.id === current ? 'font-semibold' : ''}">{option.name}</span>
          <RoomChatCount count={chatsIn(option.id, counts)} class="order-first" />
        </span>
        <span class="flex shrink-0 items-center gap-1.5">
          <RoomWorkingSpinner agents={working} />
          {#if waiting > 0}
            <span
              class="rounded-full bg-primary px-1.5 text-[10px] font-semibold leading-4 text-primary-foreground"
              title="{waiting} waiting on you">{waiting}</span>
          {/if}
        </span>
      </DropdownMenu.Item>
    {/each}
    <DropdownMenu.Separator />
    {#if quietCount > 0}
      <DropdownMenu.Item
        onclick={() => router.visit(`/accounts/${accountId}/rooms`)}
        class="text-xs text-muted-foreground"
        title="Rooms with nothing pinned and nothing waiting on you"
        data-testid="quiet-rooms">
        {quietRoomsLabel(quietCount)}
      </DropdownMenu.Item>
    {/if}
    <DropdownMenu.Item
      onclick={() => router.visit(`/accounts/${accountId}/rooms`)}
      class="text-muted-foreground"
      data-testid="manage-rooms">
      Manage rooms…
    </DropdownMenu.Item>
  </DropdownMenu.Content>
</DropdownMenu.Root>
