<script>
  import { editAccountAgentPath } from '@/routes';
  import { chatTimelineItems } from '$lib/chat-timeline';
  import * as Card from '$lib/components/shadcn/card/index.js';
  import PendingVoiceNote from '$lib/components/chat/PendingVoiceNote.svelte';
  import MessageBubble from '$lib/components/chat/MessageBubble.svelte';
  import AgentRuntimeActivityCard from '$lib/components/chat/AgentRuntimeActivityCard.svelte';
  import { Spinner } from 'phosphor-svelte';
  import { tick } from 'svelte';
  import { fade } from 'svelte/transition';
  import { formatTime, formatDate } from '$lib/utils';
  import { shouldShowTimestampForMessages, timestampLabelForMessages } from '$lib/chat-message-state';

  let {
    messagesContainer = $bindable(),
    agents = [],
    accountId,
    loadingMore = false,
    hasMore = false,
    oldestId = null,
    visibleMessages = [],
    runtimeInteractions = [],
    allMessages = [],
    chat = null,
    showAllMessages = false,
    showMessageTelemetry = false,
    lastMessageIsHiddenThinking = false,
    shouldShowSendingPlaceholder = false,
    isTimedOut = false,
    pendingVoiceNote = null,
    streamingThinking = {},
    shikiTheme = 'catppuccin-latte',
    showAgentPrompt = false,
    handleScroll = () => {},
    loadMoreMessages = () => {},
    shouldShowTimestamp = () => false,
    timestampLabel = () => '',
    startEditingMessage = () => {},
    deleteMessage = () => {},
    openImageLightbox = () => {},
    requestVoice = () => {},
  } = $props();

  const setupAgents = $derived(agents.filter((agent) => agent.inference_setup_message));
  const timelineItems = $derived(chatTimelineItems(allMessages, visibleMessages, runtimeInteractions));

  // Measure before adding sections: after a tall update, a reader who was
  // following the bottom may already be more than 100px away from it.
  $effect.pre(() => {
    timelineItems;
    pendingVoiceNote;
    const container = messagesContainer;
    if (!container) return;
    const following = container.scrollTop + container.clientHeight >= container.scrollHeight - 100;
    if (following)
      tick().then(() => {
        container.scrollTop = container.scrollHeight;
      });
  });

  function shouldShowTimelineTimestamp(index) {
    if (timelineItems[index]?.interaction?.active) return false;
    return shouldShowTimestampForMessages(timelineItems, index);
  }

  function timelineTimestampLabel(index) {
    return timestampLabelForMessages(timelineItems, index, { formatDate, formatTime });
  }
</script>

<!-- Messages container -->
<div
  bind:this={messagesContainer}
  onscroll={handleScroll}
  data-testid="chat-messages"
  class="flex-1 min-h-0 overflow-y-auto px-3 md:px-6 py-4">
  <div
    class="space-y-4"
    class:h-full={timelineItems.length === 0 && setupAgents.length === 0 && !pendingVoiceNote}
    data-chat-content>
    {#if loadingMore}
      <div class="flex justify-center py-4">
        <Spinner size={24} class="animate-spin text-muted-foreground" />
      </div>
    {:else if hasMore && oldestId}
      <div class="flex justify-center py-2">
        <button onclick={loadMoreMessages} class="text-sm text-muted-foreground hover:text-foreground">
          Load earlier messages
        </button>
      </div>
    {/if}

    {#if pendingVoiceNote && !timelineItems?.length}
      <!-- Their first message is on its way: the note below, not the invitation to write one. -->
    {:else if !Array.isArray(timelineItems) || timelineItems.length === 0}
      <div class="flex items-center justify-center" class:h-full={setupAgents.length === 0}>
        <div class="text-center text-muted-foreground">
          <p>Start the conversation by sending a message below.</p>
        </div>
      </div>
    {:else}
      {#each timelineItems as item, index (item.id)}
        {#if shouldShowTimelineTimestamp(index)}
          <div class="flex items-center gap-4 my-6">
            <div class="flex-1 border-t border-border"></div>
            <div class="px-3 py-1 bg-muted rounded-full text-xs font-medium text-muted-foreground">
              {timelineTimestampLabel(index)}
            </div>
            <div class="flex-1 border-t border-border"></div>
          </div>
        {/if}

        {#if item.type === 'message'}
          {@const message = item.message}
          <MessageBubble
            {message}
            {accountId}
            chatId={chat?.id}
            progressMessages={item.group.runKey ? item.group.messages : []}
            progressContinued={item.group.continued}
            isLastVisible={index === timelineItems.length - 1}
            isGroupChat={chat?.manual_responses}
            {showMessageTelemetry}
            streamingThinking={streamingThinking[message.id] || ''}
            sectionThinking={streamingThinking}
            {shikiTheme}
            onedit={startEditingMessage}
            ondelete={deleteMessage}
            onimagelightbox={openImageLightbox}
            onvoice={requestVoice} />
        {:else if item.type === 'runtime_interaction'}
          <AgentRuntimeActivityCard interaction={item.interaction} {accountId} />
        {/if}
      {/each}

      <!-- Thinking bubble when last message is hidden (tool call or empty assistant) - only shown when not showing all messages -->
      {#if !showAllMessages && lastMessageIsHiddenThinking}
        {@const lastMessage = allMessages[allMessages.length - 1]}
        <div class="flex justify-start">
          <div class="max-w-[85%] md:max-w-[70%]">
            <Card.Root>
              <Card.Content class="p-4">
                <div class="flex items-center gap-2 text-muted-foreground">
                  <Spinner size={16} class="animate-spin" />
                  <span class="text-sm">{lastMessage?.tool_status || 'Thinking...'}</span>
                </div>
              </Card.Content>
            </Card.Root>
          </div>
        </div>
      {/if}

      <!-- Sending message placeholder (show while waiting for assistant response) -->
      {#if shouldShowSendingPlaceholder && !pendingVoiceNote}
        <div class="flex justify-start">
          <div class="max-w-[85%] md:max-w-[70%]">
            <Card.Root>
              <Card.Content class="p-4">
                {#if isTimedOut}
                  <div class="text-red-600 text-sm mb-2">
                    It appears there might have been an error while sending the message.
                  </div>
                {:else}
                  <div class="flex items-center gap-2 text-muted-foreground">
                    <Spinner size={16} class="animate-spin" />
                    <span class="text-sm">Sending message...</span>
                  </div>
                {/if}
              </Card.Content>
            </Card.Root>
          </div>
        </div>
      {/if}

      <!-- Agent prompt for group chats after sending a message -->
      {#if showAgentPrompt && chat?.manual_responses}
        <div class="flex justify-start" transition:fade={{ duration: 200 }}>
          <div class="max-w-[85%] md:max-w-[70%]">
            <Card.Root class="border-dashed border-2 border-muted-foreground/30 bg-muted/20">
              <Card.Content class="p-4">
                <div class="text-muted-foreground text-sm">Please select a resident to respond</div>
              </Card.Content>
            </Card.Root>
          </div>
        </div>
      {/if}
    {/if}
    {#if pendingVoiceNote}
      <PendingVoiceNote note={pendingVoiceNote} />
    {/if}
    {#each setupAgents as agent (agent.id)}
      <p role="status" aria-label="Resident setup" class="rounded-lg border p-4 text-sm text-muted-foreground">
        {agent.name}: {agent.inference_setup_message}
        <a class="text-primary underline" href={editAccountAgentPath(accountId, agent.id)}>Edit {agent.name}</a>
      </p>
    {/each}
  </div>
</div>
