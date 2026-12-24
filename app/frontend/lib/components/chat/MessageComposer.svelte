<script>
  import { onMount, tick } from 'svelte';
  import { ConversationDraft, watchDraftPage } from '$lib/conversation-draft';
  import { ArrowUp, Spinner } from 'phosphor-svelte';
  import FileUploadInput from '$lib/components/chat/FileUploadInput.svelte';
  import { fileDropZone } from '$lib/file-drop-zone';
  import { filesFromPaste } from '$lib/file-upload-rules';
  import MicButton from '$lib/components/chat/MicButton.svelte';
  import VoiceModePanel from '$lib/components/chat/VoiceModePanel.svelte';
  import VoiceModeButton from '$lib/components/chat/VoiceModeButton.svelte';
  import DraftNotices from '$lib/components/chat/DraftNotices.svelte';
  import TypingIndicator from '$lib/components/chat/TypingIndicator.svelte';
  import { holdForRecording } from '$lib/recording-guard';
  import { withTranscript } from '$lib/voice-note-recovery';
  import { takeVoiceStart } from '$lib/voice-mode-start';
  import { wantsEditLast } from '$lib/edit-last-message';
  import { postChatMessage } from '$lib/post-chat-message';
  import { accountChatMessagesPath } from '@/routes';
  import * as logging from '$lib/logging';

  let {
    accountId,
    chatId,
    userId,
    disabled = false,
    manualResponses = false,
    fileUploadConfig = {},
    // VoiceMode.status_for the account: offered (the wave button is shown in
    // place of Send while the composer is empty), available (it can be
    // pressed), and the reason when it cannot.
    voiceMode = { offered: false, available: false, reason: null },
    messages = [],
    onsent,
    onwaiting,
    onerror,
    onagentprompt,
    // Up arrow in an empty box (desktop): asks the page to edit your last
    // message, passing the textarea to refocus afterwards. Returns true when it did.
    oneditlast,
    // ({ durationMs }) when a voice note stops, null once its message is in or it failed.
    onvoicenote,
  } = $props();

  let selectedFiles = $state([]);
  let uploader = $state(null);
  let submitting = $state(false);
  let pendingAudioSignedId = $state(null);
  let textareaRef = $state(null);
  let draft;
  let draftState = $state({ content: '', status: 'Loading draft…', recoveries: [] });
  let voiceOpen = $state(false);
  let voiceNotice = $state('');
  let micDictating = $state(false);
  let voiceNote = $state(null);

  function setVoiceNote(note) {
    if (voiceNote !== note) onvoicenote?.(note);
    voiceNote = note;
  }

  const composerEmpty = $derived(!draftState.content.trim() && selectedFiles.length === 0);
  const showWave = $derived(
    Boolean(voiceMode?.offered) && composerEmpty && !submitting && !disabled && !draftState.locked
  );

  // A transcribed voice note's audio is attached only in memory until its message is sent; keep
  // background refreshes (and the reload a deploy turns them into) off until then. Taken before
  // the mic button lets go of its own hold, so there is no gap for a refresh to slip through.
  let releaseAudioHold = null;
  function setPendingAudio(signedId) {
    pendingAudioSignedId = signedId;
    if (signedId) releaseAudioHold ??= holdForRecording({ warn: false });
    else {
      releaseAudioHold?.();
      releaseAudioHold = null;
    }
  }

  onMount(() => {
    if (takeVoiceStart() && voiceMode?.available && !disabled) voiceOpen = true; // New Chat's wave, taken once
    draft = new ConversationDraft({
      userId,
      accountId,
      chatId,
      url: `${accountChatMessagesPath(accountId, chatId).replace(/\/messages$/, '')}/draft`,
      onchange: (state) => {
        draftState = state;
        tick().then(autoResize);
      },
    });
    draftState = draft.snapshot();
    draft.refresh();
    const unwatch = watchDraftPage(draft, {
      userId,
      onlogout: () => {
        const signedOut = { content: '', status: 'Signed out—reload before editing', recoveries: [], conflict: null };
        draftState = { ...draftState, ...signedOut, locked: true };
      },
    });
    return () => {
      unwatch();
      draft.dispose();
      setPendingAudio(null);
      setVoiceNote(null);
    };
  });

  // Random placeholder (10% chance for the tip)
  const placeholder =
    Math.random() < 0.1 ? 'Did you know? Press shift-enter for a new line...' : 'Type your message...';

  async function sendMessage() {
    if (submitting || disabled || !draft) {
      logging.debug('Already submitting, returning');
      return;
    }

    if (composerEmpty) {
      logging.debug('Empty message and no files, returning');
      return;
    }

    // Signal waiting state to parent
    onwaiting?.();

    submitting = true;

    try {
      const sent = await draft.beginSend();
      const { ok, data, error } = await postChatMessage({
        accountId,
        chatId,
        userId,
        sent,
        files: selectedFiles,
        audioSignedId: pendingAudioSignedId,
      });

      if (!ok) {
        draft.failed(data.draft);
        throw new Error(error);
      }

      if (!data.draft) {
        const reason = data.duplicate
          ? 'That matches the last message in this conversation; your draft has been kept'
          : 'Message was not consumed; your draft has been kept';
        throw new Error(reason);
      }
      draft.sent(sent, data.draft);
      if (draft.disposed) return;
      submitting = false;
      selectedFiles = [];
      setPendingAudio(null);
      autoResize();
      if (!data.duplicate || data.id) onsent?.(data);
      if (manualResponses && !data.duplicate) onagentprompt?.();
    } catch (error) {
      logging.error('Message send failed:', error);
      draft.failed();
      submitting = false;
      // The draft keeps the text for a retry; keep the voice note's audio (and its hold) too.
      onerror?.(error?.message || 'Failed to send message');
    } finally {
      setVoiceNote(null);
    }
  }

  function handleTranscription(text, audioSignedId, { retry = false } = {}) {
    setPendingAudio(audioSignedId || null);
    // Sent at once only into an empty box. Text already there (typed, or synced from another
    // device) is kept ahead of it, and a retried note too waits for the person to send it.
    const waits = retry || !!draftState.content.trim();
    draft.edit(withTranscript(draftState.content, text));
    if (waits) {
      setVoiceNote(null);
      tick().then(autoResize);
      return;
    }
    sendMessage();
    if (!submitting) setVoiceNote(null); // nothing went out
  }

  function handleKeydown(event) {
    if (event.key === 'Enter' && !event.shiftKey) {
      event.preventDefault();
      // Not during a voice note: its own send must be the one that goes (it carries the audio).
      if (!micDictating && !voiceNote) sendMessage();
      return;
    }
    const busy = submitting || disabled || draftState.locked || !!draftState.conflict;
    // Strictly empty: blank lines are still lines the arrow moves through, and a
    // transcribed voice note waiting to send is not nothing.
    const empty = draftState.content === '' && selectedFiles.length === 0 && !pendingAudioSignedId;
    if (oneditlast && wantsEditLast(event, { empty, busy })) {
      if (oneditlast(textareaRef)) event.preventDefault();
    }
  }

  // A screenshot or image on the clipboard becomes an attachment; text pastes as text.
  function handlePaste(event) {
    if (submitting || disabled) return;
    const files = filesFromPaste(event.clipboardData);
    if (files.length === 0) return;
    event.preventDefault();
    uploader?.addFiles(files);
  }

  function autoResize() {
    if (!textareaRef) return;
    textareaRef.style.height = 'auto';
    textareaRef.style.height = `${Math.min(textareaRef.scrollHeight, 240)}px`;
  }
</script>

<!-- Message input -->
<div
  class="shrink-0 border-t border-border bg-muted/30 p-2 sm:p-3 md:p-4 data-[file-drag]:bg-primary/10 data-[file-drag]:ring-2 data-[file-drag]:ring-inset data-[file-drag]:ring-primary"
  data-testid="message-composer"
  use:fileDropZone={{ onfiles: (files) => uploader?.addFiles(files), disabled: submitting || disabled }}>
  <TypingIndicator {chatId} {userId} content={draftState.content} dictating={micDictating} />
  {#if voiceOpen}
    <VoiceModePanel
      {accountId}
      {chatId}
      {userId}
      {messages}
      onsent={(data) => onsent?.(data)}
      onerror={(message) => onerror?.(message)}
      onend={() => (voiceOpen = false)} />
  {:else}
    <div class="grid grid-cols-[auto_minmax(0,1fr)_auto_auto] gap-1.5 sm:gap-2 md:gap-3 items-start">
      <FileUploadInput
        bind:this={uploader}
        bind:files={selectedFiles}
        disabled={submitting || disabled}
        maxSize={fileUploadConfig.max_size || 50 * 1024 * 1024} />

      <div class="min-w-0 col-start-2 row-start-1">
        <textarea
          bind:this={textareaRef}
          value={voiceNote && submitting ? '' : draftState.content}
          readonly={!!voiceNote}
          onpaste={handlePaste}
          onkeydown={handleKeydown}
          oninput={(event) => {
            draft?.edit(event.currentTarget.value);
            if (!event.currentTarget.value.trim()) setPendingAudio(null); // its words were cleared
            autoResize();
          }}
          {placeholder}
          disabled={disabled || draftState.locked}
          class="w-full resize-none border border-input rounded-md px-2.5 sm:px-3 py-2 text-base md:text-sm bg-background
               focus:outline-none focus:ring-2 focus:ring-ring focus:border-transparent
               min-h-[40px] max-h-[min(240px,35dvh)] overflow-y-auto disabled:opacity-50 disabled:cursor-not-allowed"
          style:max-height="min(240px, calc(var(--chat-viewport-height, 100dvh) * 0.35))"
          rows="1"></textarea>
      </div>
      <div class="col-start-3 row-start-1">
        <!-- One recording per message: a note waiting for Send is sent, or cleared, first. -->
        <MicButton
          disabled={submitting || disabled || !!pendingAudioSignedId}
          {accountId}
          {chatId}
          {userId}
          onsuccess={handleTranscription}
          onerror={(message) => onerror?.(message)}
          onstopped={setVoiceNote}
          onrecordingchange={(active) => (micDictating = active)} />
      </div>
      {#if micDictating || voiceNote}
        <!-- Recording or transcribing: stop is the only control (voice mode here lost the note). -->
      {:else if showWave}
        <VoiceModeButton {voiceMode} bind:notice={voiceNotice} onopen={() => (voiceOpen = true)} />
      {:else}
        <button
          onclick={sendMessage}
          disabled={(!draftState.content.trim() && selectedFiles.length === 0) ||
            submitting ||
            disabled ||
            !!draftState.conflict}
          aria-label="Send message"
          class="col-start-4 row-start-1 h-10 w-10 p-0 inline-flex items-center justify-center rounded-md bg-primary text-primary-foreground hover:bg-primary/90 disabled:pointer-events-none disabled:opacity-50">
          {#if submitting}
            <Spinner size={16} class="animate-spin" />
          {:else}
            <ArrowUp size={16} />
          {/if}
        </button>
      {/if}
    </div>
    {#if voiceNotice}
      <p class="mt-2 text-sm text-muted-foreground" role="status" data-testid="voice-mode-notice">{voiceNotice}</p>
    {/if}
  {/if}
  <DraftNotices
    {draftState}
    onresolve={(keep) => draft.resolve(keep).catch((e) => onerror?.(e.message))}
    onrecover={(copy) => draft.recover(copy)} />
</div>
