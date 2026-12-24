<script>
  import AgentTriggerBar from '$lib/components/chat/AgentTriggerBar.svelte';
  import MessageComposer from '$lib/components/chat/MessageComposer.svelte';
  import { page } from '@inertiajs/svelte';

  let {
    chat,
    agents = [],
    accountId,
    showUsage = false,
    // No longer disables the trigger bar: asking a busy resident queues a
    // wake (PendingWake), and the bar marks who is running itself.
    agentIsResponding = false,
    activeRuntimeAgentIds = [],
    runtimeInteractions = [],
    latestReplies = {},
    fileUploadConfig = {},
    voiceMode = { offered: false, available: false, reason: null },
    messages = [],
    onAgentTrigger = () => {},
    onSent = () => {},
    onWaiting = () => {},
    onError = () => {},
    onAgentPrompt = () => {},
    onEditLast = null,
    onVoiceNote = () => {},
  } = $props();
</script>

{#if chat?.manual_responses && agents?.length > 0}
  <AgentTriggerBar
    {agents}
    {accountId}
    {showUsage}
    chatId={chat.id}
    disabled={!chat?.respondable}
    {activeRuntimeAgentIds}
    {runtimeInteractions}
    {latestReplies}
    onTrigger={onAgentTrigger} />
{/if}

{#if chat && !chat.respondable}
  <div
    class="border-t border-amber-500 bg-amber-50 dark:bg-amber-950/30 px-4 py-2 text-center text-amber-700 dark:text-amber-400 text-sm">
    {#if chat.discarded}
      This conversation has been deleted.
    {:else}
      This conversation has been archived.
    {/if}
  </div>
{/if}

{#key `${$page.props.user?.id}:${accountId}:${chat?.id}`}
  <MessageComposer
    userId={$page.props.user?.id}
    {accountId}
    chatId={chat?.id}
    disabled={!chat?.respondable}
    manualResponses={chat?.manual_responses}
    {fileUploadConfig}
    {voiceMode}
    {messages}
    onsent={onSent}
    onwaiting={onWaiting}
    onerror={onError}
    onagentprompt={onAgentPrompt}
    oneditlast={onEditLast}
    onvoicenote={onVoiceNote} />
{/key}
