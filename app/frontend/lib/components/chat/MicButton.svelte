<script>
  import { Microphone, MicrophoneSlash, Spinner } from 'phosphor-svelte';
  import { onDestroy, onMount } from 'svelte';
  import { micHeadStart, micOpensOnHover } from '$lib/mic-head-start';
  import { holdForRecording } from '$lib/recording-guard';
  import { abandonRecorder, micErrorMessage, stopStream, voiceNoteRecorder } from '$lib/mic-recorder';
  import {
    clearRecovery,
    loadRecovery,
    readTranscription,
    saveRecovery,
    signedIdForm,
    transcriptionRequest,
    uploadForm,
  } from '$lib/voice-note-recovery';
  import VoiceNoteRecoveryCard from './VoiceNoteRecoveryCard.svelte';

  const MIN_AUDIO_BYTES = 1000;

  // onstopped({ durationMs }) when a recording stops; onstopped(null) if no words will come of it.
  let { disabled = false, accountId, chatId, userId, onsuccess, onerror, onrecordingchange, onstopped } = $props();

  let state = $state('idle');

  let mediaRecorder = null;
  const mic = micHeadStart({
    isIdle: () => state === 'idle' && !disabled,
    opensOnHover: () => micOpensOnHover(userId),
  });
  $effect(() => void (disabled && mic.drop()));
  let destroyed = false;
  let recordingSince = 0;
  // Held from the moment recording starts until the transcript (or an error) is back, so a
  // background refresh after a deploy cannot reload the page and lose the audio.
  let releaseHold = null;

  function release() {
    releaseHold?.();
    releaseHold = null;
  }

  // A recording whose transcription failed (#453): its bytes (kept in the tab until it is
  // transcribed or discarded), the server's reference if it has one, and what we can honestly
  // say about where it is ('saved' | 'unconfirmed' | 'unsaved' | 'gone').
  let failure = $state(null);
  let failureHold = null;
  const scope = () => ({ userId, accountId, chatId });

  // Warn before leaving while a reload would lose the recording: it is only in this tab, or the
  // server has it but this browser could not remember where. Called synchronously after every
  // change to `failure`, before the recording's own hold is let go, so there is no gap.
  function syncFailureHold() {
    const atRisk = !!failure?.blob && !(failure.saved === 'saved' && failure.persisted);
    if (atRisk && !failureHold) failureHold = holdForRecording();
    if (!atRisk && failureHold) {
      failureHold();
      failureHold = null;
    }
  }

  onMount(() => {
    const recovered = userId ? loadRecovery(scope()) : null;
    if (!recovered) return;
    if (recovered.expired) {
      clearRecovery(scope());
      failure = {
        saved: 'gone',
        error: 'A voice note that failed to transcribe has expired and is no longer available.',
      };
    } else {
      failure = { ...recovered, saved: 'saved', persisted: true, retryable: true, recovered: true };
    }
    state = 'failed';
  });

  onDestroy(() => {
    destroyed = true;
    mic.end();
    if (mediaRecorder?.state === 'recording') abandonRecorder(mediaRecorder);
    release();
    failureHold?.();
    failureHold = null;
  });

  const isRecording = $derived(state === 'recording');
  const isStarting = $derived(state === 'starting');
  const isTranscribing = $derived(state === 'transcribing');
  const isFailed = $derived(state === 'failed');
  // One value, so going from recording to transcribing does not report an end in between.
  const isDictating = $derived(isRecording || isTranscribing);
  $effect(() => (onrecordingchange?.(isDictating), () => onrecordingchange?.(false)));

  async function toggleRecording() {
    if (isRecording) {
      stopRecording();
    } else if (state === 'idle') {
      await startRecording();
    }
  }

  async function startRecording() {
    // Until the mic answers, further clicks must not start a second, unseen recorder.
    state = 'starting';
    const pressedAt = performance.now();
    let stream = null;
    try {
      stream = await mic.take();
      const micOpenMs = Math.round(performance.now() - pressedAt);
      // Left the conversation while the prompt was open: start nothing, hold nothing.
      if (destroyed) {
        stopStream(stream);
        return;
      }

      const recorder = voiceNoteRecorder(stream, async (blob) => {
        if (blob && blob.size >= MIN_AUDIO_BYTES) return transcribe(blob, blob.type, micOpenMs);
        state = 'idle';
        release();
        onstopped?.(null);
        if (blob) onerror?.('Recording too short');
      });

      // Backstop: never overwrite a recorder or hold without stopping and releasing it.
      if (mediaRecorder && mediaRecorder !== recorder) abandonRecorder(mediaRecorder);
      release();
      recorder.start();
      mediaRecorder = recorder;
      recordingSince = performance.now();
      state = 'recording';
      releaseHold = holdForRecording();
    } catch (err) {
      stopStream(stream);
      state = 'idle';
      release();
      onerror?.(micErrorMessage(err));
    }
  }

  function stopRecording() {
    if (mediaRecorder && mediaRecorder.state === 'recording') {
      // Told before the recorder stops, so the note is in the conversation at the press.
      onstopped?.({ durationMs: performance.now() - recordingSince });
      state = 'transcribing';
      mediaRecorder.stop();
    }
  }

  const request = (method, formData) => transcriptionRequest({ accountId, chatId }, method, formData);

  function succeed(result, { retry }) {
    clearRecovery(scope());
    const handover = holdForRecording({ warn: false });
    failure = null;
    syncFailureHold();
    state = 'idle';
    // Hand over without a gap: a quiet hold covers the moment between dropping the
    // recording's warning hold (so the composer's own send is not met with "discard the
    // recording?") and the composer taking its hold for the send.
    release();
    try {
      onsuccess?.(result.text, result.signedId, { retry });
    } finally {
      handover();
    }
  }

  // What the recording is after a failed attempt. The bytes stay in the tab whatever the
  // server says, until a transcription succeeds or the person discards it.
  function fail(result, bytes) {
    const blob = bytes?.blob ?? failure?.blob ?? null;
    const mimeType = bytes?.mimeType ?? failure?.mimeType ?? null;

    if (result.saved === 'saved' && (result.signedId || failure?.signedId)) {
      const signedId = result.signedId || failure.signedId;
      const expiresAt = result.expiresAt ?? failure?.expiresAt ?? null;
      const persisted = userId ? saveRecovery(scope(), { signedId, error: result.error, expiresAt }) : false;
      failure = {
        blob,
        mimeType,
        signedId,
        expiresAt,
        persisted,
        saved: 'saved',
        error: result.error,
        retryable: result.retryable !== false,
      };
    } else if (result.saved === 'gone') {
      clearRecovery(scope());
      failure = blob
        ? {
            blob,
            mimeType,
            saved: 'unsaved',
            retryable: true,
            error: `${result.error} It is still in this tab; Retry uploads it again.`,
          }
        : { saved: 'gone', error: result.error };
    } else {
      failure = {
        blob,
        mimeType,
        saved: result.saved,
        error: result.error,
        retryable: result.retryable !== false && !!blob,
      };
    }
    syncFailureHold();
    state = 'failed';
    release();
    onstopped?.(null);
  }

  async function transcribe(blob, mimeType, micOpenMs) {
    state = 'transcribing';
    const result = await readTranscription(await request('POST', uploadForm(blob, mimeType, { micOpenMs })));
    if (result.ok) succeed(result, { retry: false });
    else fail(result, { blob, mimeType });
  }

  async function retry() {
    if (!failure || failure.busy) return;
    failure.busy = 'retry';
    failure.discardError = null;
    const retrying = !!failure.signedId;
    const response = retrying
      ? await request('POST', signedIdForm(failure.signedId))
      : await request('POST', uploadForm(failure.blob, failure.mimeType));
    const result = await readTranscription(response, { retrying });
    if (result.ok) succeed(result, { retry: true });
    else fail(result);
  }

  async function discard() {
    if (!failure || failure.busy) return;
    if (failure.signedId) {
      failure.busy = 'discard';
      failure.discardError = null;
      const response = await request('DELETE', signedIdForm(failure.signedId));
      // 404: already gone, which is what was asked for.
      if (!response || !(response.ok || response.status === 404)) {
        failure.busy = null;
        failure.discardError =
          response?.status === 409
            ? 'That recording has already been sent, so it was not deleted.'
            : 'Could not delete the recording. It is still saved; try again.';
        return;
      }
    }
    clearRecovery(scope());
    failure = null;
    syncFailureHold();
    state = 'idle';
  }

  function dismiss() {
    clearRecovery(scope());
    failure = null;
    syncFailureHold();
    state = 'idle';
  }
</script>

<svelte:document onvisibilitychange={() => document.hidden && mic.drop()} />

<div class="relative">
  <button
    type="button"
    onclick={toggleRecording}
    {...mic.handlers}
    disabled={disabled || isTranscribing || isFailed}
    class="h-10 w-10 p-0 inline-flex items-center justify-center rounded-md transition-colors
           {isRecording
      ? 'bg-red-500 text-white hover:bg-red-600 animate-pulse'
      : 'hover:bg-accent hover:text-accent-foreground'}
           disabled:pointer-events-none disabled:opacity-50"
    title={isRecording
      ? 'Stop recording'
      : isStarting
        ? 'Starting…'
        : isTranscribing
          ? 'Transcribing...'
          : isFailed
            ? 'Retry or discard the voice note first'
            : 'Record voice message'}>
    {#if isStarting}
      <Spinner size={18} class="animate-spin" />
    {:else if isRecording}
      <MicrophoneSlash size={18} />
    {:else}
      <Microphone size={18} />
    {/if}
  </button>

  {#if failure}
    <VoiceNoteRecoveryCard {failure} {disabled} onretry={retry} ondiscard={discard} ondismiss={dismiss} />
  {/if}
</div>
