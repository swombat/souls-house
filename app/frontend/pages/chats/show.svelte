<script>
  import { page } from '@inertiajs/svelte';
  import { mode } from 'mode-watcher';
  import { createDynamicSync } from '$lib/use-sync';
  import { buildChatSubscriptions, chatSyncSignature, createCostsLoader } from '$lib/chat-sync-subscriptions';
  import { reloadProps } from '$lib/cable';
  import { tokenWarningLevel as getTokenWarningLevel } from '$lib/chat-utils';
  import { lastMessageIsHiddenThinking, visibleChatMessages } from '$lib/chat-message-state';
  import { createChatHistory } from '$lib/chat-history.svelte';
  import { createChatRuntimeActivity } from '$lib/chat-runtime-activity.svelte';
  import { createChatResponse } from '$lib/chat-response.svelte';
  import { createChatActions } from '$lib/chat-actions.svelte';
  import { lastEditableOwnMessage } from '$lib/edit-last-message';
  import ChatList from './ChatList.svelte';
  import ChatHeader from '$lib/components/chat/ChatHeader.svelte';
  import TokenWarningBanner from '$lib/components/chat/TokenWarningBanner.svelte';
  import ChatMessageList from '$lib/components/chat/ChatMessageList.svelte';
  import ChatInputArea from '$lib/components/chat/ChatInputArea.svelte';
  import TelegramBanner from '$lib/components/chat/TelegramBanner.svelte';
  import ChatDebug from '$lib/components/chat/chat-debug.svelte';
  import { accountSpeechEngine } from '$lib/speech-source';
  import { resetListen } from '$lib/listen';
  import ChatOverlays from '$lib/components/chat/ChatOverlays.svelte';
  import MentionJumpButton from '$lib/components/chat/MentionJumpButton.svelte';
  import ConversationCostDrawer from '$lib/components/chat/ConversationCostDrawer.svelte';
  import ConversationCommitmentsDrawer from '$lib/components/chat/ConversationCommitmentsDrawer.svelte';

  let {
    chat,
    chats = [],
    messages: recentMessages = [],
    runtime_interactions: initialRuntimeInteractions = [],
    cost_breakdown: costBreakdown = {},
    has_more_messages: serverHasMore = false,
    oldest_message_id: serverOldestId = null,
    account,
    agents = [],
    available_agents = [],
    addable_agents = [],
    show_usage_in_chat: showUsageInChat = false,
    file_upload_config = {},
    voice_mode: voiceMode = { offered: false, available: false, reason: null },
    telegram_deep_link: telegramDeepLink = null,
  } = $props();
  let showAllMessages = $state(false);
  let debugMode = $state(false);
  let showCosts = $state(false);
  let showCommitments = $state(false);
  let showMessageTelemetry = $state(false);
  let sidebarOpen = $state(false);
  let previousChatId;
  const shikiTheme = $derived(mode.current === 'dark' ? 'catppuccin-mocha' : 'catppuccin-latte');
  const isSiteAdmin = $derived($page.props.user?.site_admin ?? false);
  const thresholds = $derived($page.props.token_thresholds || { amber: 100_000, red: 150_000, critical: 200_000 });
  const contextTokens = $derived(chat?.context_tokens || 0);
  const tokenWarningLevel = $derived(getTokenWarningLevel(contextTokens, thresholds));

  const history = createChatHistory(() => ({
    account,
    chat,
    recent: recentMessages,
    hasMore: serverHasMore,
    oldestId: serverOldestId,
    setRecent: (messages) => (recentMessages = messages),
  }));
  const activity = createChatRuntimeActivity(() => ({
    account,
    chat,
    initial: initialRuntimeInteractions,
    costsOpen: showCosts,
  }));
  const response = createChatResponse(() => ({ chat, messages: history.messages }));
  const actions = createChatActions(() => ({ account, chat }), history);
  const visibleMessages = $derived(visibleChatMessages(history.messages, showAllMessages));
  const activeRuntimeAgentIds = $derived(activity.rows.filter((row) => row.active).map((row) => row.agent_id));
  const agentIsResponding = $derived(activeRuntimeAgentIds.length > 0);
  // Each resident's newest reply id, so the trigger bar releases exactly the
  // residents who answered, even when one reload brings several replies.
  const latestReplies = $derived.by(() => {
    const byAgent = {};
    for (const m of history.messages) {
      if (m.role === 'assistant' && m.author_agent_id) byAgent[m.author_agent_id] = m.id;
    }
    return byAgent;
  });
  const updateSync = createDynamicSync();
  let syncSignature = null;
  $effect(() => {
    const signature = chatSyncSignature({ account, chat });
    if (signature !== syncSignature) {
      syncSignature = signature;
      updateSync(buildChatSubscriptions({ account, chat, costsOpen: () => showCosts }));
    }
  });
  // Costs are not part of the first paint or of any refresh; opening the
  // drawer loads them.
  // The figures on screen when the drawer last asked; until new ones replace
  // them the drawer says it is loading rather than showing stale numbers.
  let costsAskedWith = $state.raw(null);
  const syncCosts = createCostsLoader((props) => {
    costsAskedWith = costBreakdown;
    reloadProps(props);
  });
  const costsLoading = $derived(
    !costBreakdown || Object.keys(costBreakdown).length === 0 || costBreakdown === costsAskedWith
  );
  $effect(() => {
    syncCosts(showCosts);
  });
  $effect(() => {
    if (chat.id !== previousChatId) {
      previousChatId = chat.id;
      showMessageTelemetry = false;
    }
  });
  // The account's voice engine (SpeechEngine) for the voice panel; a change,
  // or another conversation, stops and forgets what Listen made.
  let listenKey = null;
  $effect(() => {
    const engine = voiceMode?.speech_engine ?? 'phonon';
    accountSpeechEngine.set(engine);
    if (listenKey !== null && listenKey !== `${engine}|${chat.id}`) resetListen();
    listenKey = `${engine}|${chat.id}`;
  });

  let pendingVoiceNote = $state(null);
  function sent(message) {
    history.append(message);
    window.dispatchEvent(new CustomEvent('runtime-activity-refresh'));
    if (!chat.manual_responses) response.refreshMessages();
    history.scrollToBottom();
  }
  function sendFailed(message) {
    actions.notify(message);
    response.clearWaiting();
  }
  // Up arrow in the empty composer: open your last message in the edit drawer, as its pencil does.
  function editLast(composer) {
    if (actions.ui.editDrawerOpen) return false;
    const message = lastEditableOwnMessage(history.messages);
    if (!message) return false;
    actions.edit(message, { returnFocus: composer });
    return true;
  }
</script>

<svelte:head>
  <title>{chat?.title || 'Chat'}</title>
</svelte:head>

<div class="flex min-h-0 flex-1">
  <ChatList
    {chats}
    activeChatId={chat?.id}
    accountId={account.id}
    isOpen={sidebarOpen}
    onClose={() => (sidebarOpen = false)} />
  <main class="flex-1 flex flex-col bg-background min-w-0 min-h-0">
    <div class="relative flex min-h-0 flex-1 flex-col">
      <!-- Keep header/history scrollable when the keyboard leaves little height. -->
      <div class="flex min-h-0 flex-1 flex-col overflow-y-auto">
        <ChatHeader
          {chat}
          {account}
          {agents}
          allMessages={history.messages}
          {contextTokens}
          {thresholds}
          availableAgents={available_agents}
          addableAgents={addable_agents}
          bind:showAllMessages
          bind:debugMode
          bind:showCosts
          bind:showCommitments
          bind:showMessageTelemetry
          onsidebaropen={() => (sidebarOpen = true)}
          onassignagent={() => (actions.ui.assignAgentOpen = true)}
          onmanageresidents={() => (actions.ui.manageResidentsOpen = true)}
          onwhiteboardopen={() => (actions.ui.whiteboardOpen = true)}
          onerror={actions.notify}
          onsuccess={(message) => actions.notify(message, 'successMessage')} />
        <TokenWarningBanner level={tokenWarningLevel} {contextTokens} />
        <TelegramBanner {telegramDeepLink} {agents} chatId={chat?.id} />
        {#if debugMode && isSiteAdmin}<div
            class="border-y border-red-200 bg-red-50/70 dark:border-red-900/60 dark:bg-red-950/30"
            data-admin-only>
            <ChatDebug />
          </div>{/if}
        <ChatMessageList
          {agents}
          accountId={account.id}
          bind:messagesContainer={history.container}
          loadingMore={history.loading}
          hasMore={history.hasMore}
          oldestId={history.oldestId}
          {visibleMessages}
          runtimeInteractions={activity.rows}
          allMessages={history.messages}
          {chat}
          {showAllMessages}
          {showMessageTelemetry}
          lastMessageIsHiddenThinking={lastMessageIsHiddenThinking(history.messages)}
          shouldShowSendingPlaceholder={response.placeholder}
          isTimedOut={response.timedOut}
          {pendingVoiceNote}
          {shikiTheme}
          showAgentPrompt={response.agentPrompt}
          handleScroll={history.handleScroll}
          loadMoreMessages={history.loadMore}
          startEditingMessage={actions.edit}
          deleteMessage={actions.deleteMessage}
          openImageLightbox={actions.openImage}
          requestVoice={actions.requestVoice} />
      </div>
      <MentionJumpButton chatId={chat?.id} reveal={history.reveal} />
    </div>
    <ChatInputArea
      {chat}
      {agents}
      accountId={account.id}
      showUsage={showUsageInChat}
      {agentIsResponding}
      {activeRuntimeAgentIds}
      runtimeInteractions={activity.rows}
      {latestReplies}
      fileUploadConfig={file_upload_config}
      {voiceMode}
      messages={history.messages}
      onAgentTrigger={response.refreshMessages}
      onSent={sent}
      onWaiting={response.wait}
      onError={sendFailed}
      onAgentPrompt={response.prompt}
      onEditLast={editLast}
      onVoiceNote={(note) => (pendingVoiceNote = note)} />
  </main>
</div>

<ConversationCostDrawer bind:open={showCosts} breakdown={costBreakdown} loading={costsLoading} {contextTokens} />
<ConversationCommitmentsDrawer bind:open={showCommitments} accountId={account?.id} chatId={chat?.id} />
<ChatOverlays
  {chat}
  {account}
  availableAgents={available_agents}
  addableAgents={addable_agents}
  {shikiTheme}
  {agentIsResponding}
  bind:whiteboardOpen={actions.ui.whiteboardOpen}
  bind:editDrawerOpen={actions.ui.editDrawerOpen}
  editingMessageId={actions.ui.editingMessageId}
  editingContent={actions.ui.editingContent}
  errorMessage={actions.ui.errorMessage}
  successMessage={actions.ui.successMessage}
  bind:assignAgentOpen={actions.ui.assignAgentOpen}
  assigningAgent={actions.ui.assigningAgent}
  {agents}
  bind:manageResidentsOpen={actions.ui.manageResidentsOpen}
  manageResidentsProcessing={actions.ui.manageResidentsProcessing}
  bind:lightboxOpen={actions.ui.lightboxOpen}
  bind:lightboxImage={actions.ui.lightboxImage}
  lightboxImages={actions.ui.lightboxImages}
  onEditSaved={actions.editSaved}
  onEditClosed={actions.editClosed}
  onError={actions.notify}
  onAssignAgent={actions.assignToAgent}
  onSaveResidents={actions.saveResidents} />
