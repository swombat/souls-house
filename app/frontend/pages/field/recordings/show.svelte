<script>
  import { onMount, tick } from 'svelte';
  import { Link, page, router } from '@inertiajs/svelte';
  import { createDynamicSync } from '$lib/use-sync';
  import { reloadProps } from '$lib/cable';
  import * as Card from '$lib/components/shadcn/card/index.js';
  import { Button } from '$lib/components/shadcn/button/index.js';
  import SpeakerCard from '$lib/components/field/SpeakerCard.svelte';
  import RecordingNotes from '$lib/components/field/RecordingNotes.svelte';
  import TranscriptTurns from '$lib/components/field/TranscriptTurns.svelte';
  import ShareTranscript from '$lib/components/field/ShareTranscript.svelte';
  import ReaderMode from '$lib/components/ReaderMode.svelte';
  import { transcriptPlainText } from '$lib/transcript-share';
  import { formatWhen } from '$lib/field';
  import {
    activeWordIndex,
    buildTurns,
    formatDuration,
    groupSpeakers,
    nameArrival,
    NAME_SPEAKERS_PARAM,
    recordingStatusLine,
    recordingsTabPath,
    speakerKeys,
    speakerNames,
    suppliedTurns,
    timedWords,
  } from '$lib/field-recordings';
  import { ArrowClockwise, ArrowLeft, ArrowsOut, CaretLeft, CaretRight, Trash, X } from 'phosphor-svelte';

  let {
    recording,
    transcript = { revision: null, words: [] },
    speakers = [],
    shares = [],
    neighbours = {},
    voices = [],
    members_without_voice = [],
    my_voice_id = null,
    show_you_hint = false,
    suggestions_enabled = false,
    recognition_enabled = false,
    account,
  } = $props();

  // Full-screen reading of the transcript (ReaderMode); the page stays put behind it.
  let reading = $state(false);

  // The transcript's words travel in their own prop, `transcript`, with the
  // revision they belong to, so the recording's refreshes never resend them (a
  // long meeting is tens of thousands of words: 2.2 MB on 2026-10-20). While
  // the recording reports a revision the page doesn't hold the words for (it
  // finished transcribing, or someone corrected a line), the page asks for
  // them once straight away, and every recording refresh until they arrive
  // carries them too: a request lost to a disconnect is retried by the
  // reconnect's catch-up. A full visit brings both at once.
  const transcriptPending = $derived((recording.transcript_revision ?? null) !== (transcript?.revision ?? null));
  const words = $derived(transcript?.words ?? []);

  const updateSync = createDynamicSync();
  $effect(() => {
    updateSync({
      [`FieldRecording:${recording.id}`]: transcriptPending
        ? ['recording', 'speakers', 'transcript']
        : ['recording', 'speakers'],
      [`FieldVoiceActivity:${account.id}`]: ['voices', 'members_without_voice', 'my_voice_id', 'recognition_enabled'],
    });
  });
  $effect(() => {
    if (transcriptPending) reloadProps(['transcript']);
  });

  const ready = $derived(recording.status === 'ready');
  const troubled = $derived(recording.status === 'rejected' || recording.status === 'failed');
  // Supplied transcripts (brought in with the audio) have turns, not timed
  // words: no word highlighting, talk time, clips or voice samples.
  const supplied = $derived(recording.transcript_source === 'supplied');
  const turns = $derived(supplied ? suppliedTurns(recording.turns) : buildTurns(words, speakerKeys(speakers)));
  // One card per person: diarized speakers linked to one voice share a card.
  const groups = $derived(groupSpeakers(speakers));

  // Arriving from the Field list's "to name" badge (?name=1): go to Speakers
  // and, when the recording has one person in it and they're unnamed, open
  // their picker. Once: the param leaves the URL straight away, and the
  // picker key is cleared as soon as it opens, so a refresh of the recording
  // (or closing the picker to listen first) never brings it back.
  let namePicker = $state(null);
  onMount(async () => {
    const url = new URL(window.location.href);
    if (url.searchParams.get(NAME_SPEAKERS_PARAM) !== '1') return;
    url.searchParams.delete(NAME_SPEAKERS_PARAM);
    window.history.replaceState(window.history.state, '', url.pathname + url.search + url.hash);
    if (!ready) return;
    await tick();
    const section = document.getElementById('speakers');
    // Instantly, not smoothly: the picker anchors to its button, which has
    // to be where it will stay before the popover measures it.
    section?.scrollIntoView({ block: 'start' });
    const arrival = nameArrival(groups);
    if (arrival.kind === 'none') return;
    const index = groups.findIndex((group) => group.key === arrival.key);
    requestAnimationFrame(() =>
      requestAnimationFrame(() => {
        if (arrival.kind === 'open') {
          namePicker = arrival.key;
        } else {
          // On a phone the grid is one column: named cards above can push
          // this one below the fold, so bring it in before focusing it.
          const chip = section
            ?.querySelectorAll('[data-testid="speaker-card"]')
            [index]?.querySelector('[data-testid="speaker-chip"]');
          chip?.scrollIntoView({ block: 'nearest' });
          chip?.focus({ preventScroll: true });
        }
      })
    );
  });
  const speakerUrl = (speaker) => `/accounts/${account.id}/field/recordings/${recording.id}/speakers/${speaker.id}`;
  const wordList = $derived(supplied ? [] : timedWords(turns));
  const names = $derived(speakerNames(speakers));
  // What "Copy transcript" copies: the lines as shown, with today's names.
  const plainText = $derived(transcriptPlainText(turns, names));
  const totalTalkMs = $derived(speakers.reduce((sum, speaker) => sum + (speaker.talk_ms || 0), 0));
  const me = $derived($page.props?.user);
  const myName = $derived(me?.full_name || me?.first_name || '');
  const backPath = $derived(recordingsTabPath(account.id, recording.id));
  const meta = $derived(
    [
      recording.duration_ms != null ? formatDuration(recording.duration_ms) : null,
      recording.recorded_at ? `Recorded ${formatWhen(recording.recorded_at)}` : null,
      supplied ? 'Transcript brought with it' : null,
      !supplied && recording.transcript_engine && recording.transcript_engine !== 'scribe'
        ? `Transcribed in the house (${recording.transcript_engine})`
        : null,
      recording.uploader_name ? `Brought by ${recording.uploader_name}` : null,
      formatWhen(recording.created_at),
    ]
      .filter(Boolean)
      .join(' · ')
  );

  let audio = $state(null);
  let currentMs = $state(null);
  // A "Hear" clip: play from start, pause at end. The seek the clip makes for
  // itself fires a `seeking` event too; only a seek that lands somewhere else
  // (the user dragging the player, or clicking a turn) ends the clip.
  let clip = null;
  const CLIP_SEEK_TOLERANCE_MS = 50;
  const activeIndex = $derived(activeWordIndex(wordList, currentMs));

  function timeUpdate() {
    if (!audio) return;
    currentMs = Math.round(audio.currentTime * 1000);
    if (clip && currentMs >= clip.endMs) {
      audio.pause();
      clip = null;
    }
  }

  function seeking() {
    if (!audio || !clip) return;
    if (Math.abs(audio.currentTime * 1000 - clip.startMs) <= CLIP_SEEK_TOLERANCE_MS) return;
    clip = null;
  }

  function seek(ms) {
    if (!audio || ms == null) return;
    clip = null;
    audio.currentTime = ms / 1000;
    audio.play().catch(() => {});
  }

  function playClip(speaker) {
    if (!audio) return;
    clip = { startMs: speaker.clip_start_ms, endMs: speaker.clip_end_ms };
    audio.currentTime = speaker.clip_start_ms / 1000;
    audio.play().catch(() => {});
  }

  // One line corrected by hand. Resolves {ok} only when the server took it;
  // a refusal (the transcript changed meanwhile, an empty line) or a failed
  // request resolves {ok: false} with why, and the editor keeps the text.
  function saveLine(edit, text) {
    return new Promise((resolve) => {
      let settled = false;
      const settle = (result) => {
        if (settled) return;
        settled = true;
        resolve(result);
      };
      router.patch(
        `${recording.show_url}/line`,
        { line: { ...edit.address, text, was: edit.was, revision: edit.revision } },
        {
          preserveScroll: true,
          preserveState: true,
          onSuccess: () => settle({ ok: true }),
          onError: (errors) => settle({ ok: false, error: errors?.line }),
          onFinish: () => settle({ ok: false }),
        }
      );
    });
  }

  // One line given to another speaker (or "new"). Resolves like saveLine.
  function reassignLine(edit, speakerId) {
    return new Promise((resolve) => {
      let settled = false;
      const settle = (result) => {
        if (settled) return;
        settled = true;
        resolve(result);
      };
      router.patch(
        `${recording.show_url}/line_speaker`,
        { line: { ...edit.address, was: edit.was, revision: edit.revision, speaker: speakerId } },
        {
          preserveScroll: true,
          preserveState: true,
          onSuccess: () => settle({ ok: true }),
          onError: (errors) => settle({ ok: false, error: errors?.line_speaker }),
          onFinish: () => settle({ ok: false }),
        }
      );
    });
  }

  // Who a line can be given to: one entry per person, as the cards show them.
  const speakerChoices = $derived(
    groups.map((group) => ({
      id: group.speaker.id,
      name: group.speaker.name || group.speaker.default_name || group.speaker.label,
      labels: group.parts.map((part) => part.label),
    }))
  );

  function retry() {
    router.post(`${recording.show_url}/retry`);
  }

  // Site admins only (jMAQOj): a copy of this recording, sent to Scribe, so
  // the house's transcript and Scribe's can be compared side by side.
  function retranscribe() {
    const message =
      'Make a second copy of this recording and send it to ElevenLabs Scribe? ' +
      'This one keeps its transcript, named speakers and summary. The copy is paid for, ' +
      "counts against this Field's transcription allowance again, and doesn't get this one's share links.";
    if (!confirm(message)) return;
    router.post(`${recording.show_url}/retranscribe`);
  }

  // The passes that ran when the transcript landed, run again: voices this
  // Field has remembered since, and names it has learned. Only speakers nobody
  // has decided about get a guess, and a guess waits for a person to confirm.
  let lookingAgain = $state(false);
  function identifyAgain() {
    lookingAgain = true;
    router.post(
      `${recording.show_url}/identify_again`,
      {},
      {
        preserveScroll: true,
        onFinish: () => (lookingAgain = false),
      }
    );
  }

  // The same discard as the Field list's Delete: the recording leaves the
  // index, search and residents' reads; the server sends us back to the list.
  function remove() {
    const message =
      `Delete "${recording.title}" from the Field? It disappears for everyone, people and residents. ` +
      'Deleting does not reach anything a resident has already read: quotes in chats and things kept in ' +
      'memory stay where they are.' +
      (recording.dispatched ? " It has started transcribing, so deleting it doesn't give its minutes back." : '');
    if (!confirm(message)) return;
    router.delete(recording.show_url);
  }

  // The server answers 204, not an Inertia page, so this is a plain request.
  let hintDismissed = $state(false);
  function dismissHint() {
    hintDismissed = true;
    const csrfToken = document.querySelector('meta[name="csrf-token"]')?.getAttribute('content');
    fetch(`/accounts/${account.id}/field/recordings/dismiss_you_hint`, {
      method: 'POST',
      headers: { 'X-CSRF-Token': csrfToken || '', Accept: 'application/json' },
    }).catch(() => {});
  }
</script>

<svelte:head>
  <title>{recording.title} · Field</title>
</svelte:head>

<div class="p-8 max-w-5xl mx-auto space-y-6">
  <div>
    <div class="flex items-center justify-between gap-3">
      <Link href={backPath} class="text-sm text-muted-foreground hover:text-foreground inline-flex items-center gap-1">
        <ArrowLeft class="size-4" /> Recordings
      </Link>
      <!-- Previous and next follow the Recordings list (newest first). On a
           laptop, hovering shows a second, pale amber pair (the unnamed-speakers badge colour) underneath that skips to
           the nearest recording with a speaker still to name. -->
      <nav class="group relative" aria-label="Other recordings" data-testid="recording-neighbours">
        <div class="flex items-center gap-1">
          {#if neighbours.previous}
            <Link
              href={neighbours.previous.url}
              title={neighbours.previous.title}
              class="text-sm text-muted-foreground hover:text-foreground inline-flex items-center gap-1 rounded-md px-2 py-1 hover:bg-muted"
              data-testid="recording-previous">
              <CaretLeft class="size-4" /> Previous
            </Link>
          {:else}
            <span
              class="text-sm text-muted-foreground/40 inline-flex items-center gap-1 px-2 py-1"
              aria-disabled="true">
              <CaretLeft class="size-4" /> Previous
            </span>
          {/if}
          {#if neighbours.next}
            <Link
              href={neighbours.next.url}
              title={neighbours.next.title}
              class="text-sm text-muted-foreground hover:text-foreground inline-flex items-center gap-1 rounded-md px-2 py-1 hover:bg-muted"
              data-testid="recording-next">
              Next <CaretRight class="size-4" />
            </Link>
          {:else}
            <span
              class="text-sm text-muted-foreground/40 inline-flex items-center gap-1 px-2 py-1"
              aria-disabled="true">
              Next <CaretRight class="size-4" />
            </span>
          {/if}
        </div>
        {#if neighbours.previous_waiting || neighbours.next_waiting}
          <div
            class="absolute right-0 top-full z-20 hidden pt-1 md:group-hover:block md:group-focus-within:block"
            data-testid="recording-waiting-neighbours">
            <div class="flex items-center gap-1 whitespace-nowrap">
              {#if neighbours.previous_waiting}
                <Link
                  href={neighbours.previous_waiting.url}
                  title={`${neighbours.previous_waiting.title}: has speakers to name`}
                  class="text-xs inline-flex items-center gap-1 rounded-md px-2 py-1 bg-amber-100 text-amber-800 hover:bg-amber-200 dark:bg-amber-950 dark:text-amber-300 dark:hover:bg-amber-900"
                  data-testid="recording-previous-waiting">
                  <CaretLeft class="size-3.5" /> Previous unnamed
                </Link>
              {/if}
              {#if neighbours.next_waiting}
                <Link
                  href={neighbours.next_waiting.url}
                  title={`${neighbours.next_waiting.title}: has speakers to name`}
                  class="text-xs inline-flex items-center gap-1 rounded-md px-2 py-1 bg-amber-100 text-amber-800 hover:bg-amber-200 dark:bg-amber-950 dark:text-amber-300 dark:hover:bg-amber-900"
                  data-testid="recording-next-waiting">
                  Next unnamed <CaretRight class="size-3.5" />
                </Link>
              {/if}
            </div>
          </div>
        {/if}
      </nav>
    </div>
    <div class="flex items-start justify-between gap-3 mt-2">
      <h1 class="text-3xl font-bold break-words min-w-0">{recording.title}</h1>
      <Button
        variant="ghost"
        size="sm"
        class="shrink-0 text-muted-foreground hover:text-destructive"
        onclick={remove}
        title="Delete recording"
        aria-label="Delete recording"
        data-testid="delete-recording">
        <Trash class="size-4" /> Delete
      </Button>
    </div>
    <p class="text-muted-foreground mt-1">{meta}</p>
    {#if recording.retranscribable}
      <Button
        variant="ghost"
        size="sm"
        class="mt-1 -ml-3 text-muted-foreground"
        onclick={retranscribe}
        title="A copy of this recording, transcribed by ElevenLabs Scribe, to compare with this one"
        data-testid="retranscribe-scribe">
        <ArrowClockwise class="size-4" /> Re-transcribe with Scribe
      </Button>
    {/if}
    {#if recording.note}
      <p class="mt-3 whitespace-pre-wrap">{recording.note}</p>
    {/if}
    {#if recording.source_path}
      <p class="mt-1 text-xs text-muted-foreground break-all" data-testid="recording-source">
        From {recording.source_path}
      </p>
    {/if}
  </div>

  {#if recording.audio_url}
    <audio
      bind:this={audio}
      src={recording.audio_url}
      controls
      preload="metadata"
      class="w-full"
      ontimeupdate={timeUpdate}
      onseeking={seeking}
      data-testid="recording-audio"></audio>
  {/if}

  <RecordingNotes {recording} />

  {#if !ready}
    <Card.Root>
      <Card.Content class="py-10 text-center space-y-3">
        <p class={troubled ? 'text-destructive' : 'text-muted-foreground'} data-testid="recording-status">
          {recordingStatusLine(recording)}
        </p>
        {#if !troubled}
          <p class="text-sm text-muted-foreground">
            You can leave this page. The transcript will be here when it's done.
          </p>
        {/if}
        {#if recording.retryable}
          <Button variant="outline" size="sm" onclick={retry}><ArrowClockwise class="size-4" /> Try again</Button>
        {/if}
      </Card.Content>
    </Card.Root>
  {:else}
    <section id="speakers" class="scroll-mt-4 space-y-3">
      {#if show_you_hint && !hintDismissed}
        <div class="flex items-center gap-2 text-sm rounded-md bg-muted px-3 py-2" data-testid="you-hint">
          <p class="flex-1">Is one of these you? Tap <em>You</em> on their card.</p>
          <button class="text-muted-foreground hover:text-foreground" aria-label="Dismiss" onclick={dismissHint}>
            <X class="size-4" />
          </button>
        </div>
      {/if}
      {#if suggestions_enabled && !supplied}
        <p class="text-xs text-muted-foreground" data-testid="suggestions-disclosure">
          Names may be suggested from what's said: the transcript, title and note, with the names of this Field's voices
          and members, are sent to Google Gemini (through OpenRouter) for that. A suggestion is only ever shown here,
          for a person to confirm or dismiss.
        </p>
      {/if}
      <div class="flex items-center justify-end gap-3">
        {#if (recognition_enabled || suggestions_enabled) && !supplied}
          <Button
            variant="ghost"
            size="sm"
            class="text-muted-foreground"
            onclick={identifyAgain}
            disabled={lookingAgain}
            title="Look for voices and names this Field has learned since this transcript was made"
            data-testid="identify-again">
            <ArrowClockwise class="size-4" /> Look for known voices again
          </Button>
        {/if}
        <Link
          href={`/accounts/${account.id}/field/voices`}
          class="text-sm text-muted-foreground hover:text-foreground underline-offset-2 hover:underline"
          >Voices this Field knows</Link>
      </div>
      <div class="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
        {#each groups as group (group.key)}
          <SpeakerCard
            speaker={group.speaker}
            parts={group.parts}
            {speakerUrl}
            {totalTalkMs}
            onPlayClip={playClip}
            onSeek={seek}
            recognitionEnabled={recognition_enabled && !supplied}
            accountId={account.id}
            recordingId={recording.id}
            url={speakerUrl(group.speaker)}
            with={group.parts.filter((part) => part.id !== group.speaker.id).map((part) => part.id)}
            {voices}
            members={members_without_voice}
            myVoiceId={my_voice_id}
            myUserId={me?.id}
            {myName}
            autoOpen={namePicker === group.key}
            onAutoOpened={() => (namePicker = null)} />
        {/each}
      </div>
    </section>

    {#if turns.length}
      <Card.Root>
        <Card.Content class="p-6">
          <div class="flex items-center justify-between gap-3 mb-4">
            <h2 class="text-lg font-semibold">Transcript</h2>
            <div class="flex items-center gap-2">
              <Button
                variant="outline"
                size="sm"
                onclick={() => (reading = true)}
                title="Read the transcript full screen"
                data-testid="transcript-expand">
                <ArrowsOut class="size-4" /> Expand
              </Button>
              <ShareTranscript text={plainText} sharesUrl={`${recording.show_url}/shares`} {shares} />
            </div>
          </div>
          <!-- One TranscriptTurns, moved into the reader rather than remounted, so a line being edited survives Expand and ×. -->
          <ReaderMode open={reading} title={recording.title} subtitle="Transcript" onClose={() => (reading = false)}>
            <TranscriptTurns
              {turns}
              {names}
              {activeIndex}
              onSeek={seek}
              onSave={saveLine}
              onReassign={reassignLine}
              choices={speakerChoices}
              revision={transcript.revision} />
          </ReaderMode>
        </Card.Content>
      </Card.Root>
    {:else}
      <p class="text-muted-foreground">No words were heard in this recording.</p>
    {/if}
  {/if}
</div>
