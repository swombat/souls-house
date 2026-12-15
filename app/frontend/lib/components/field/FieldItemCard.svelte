<script>
  // One item in the Field list: what it is, who brought it, when, its tags.
  import * as Card from '$lib/components/shadcn/card/index.js';
  import { formatWhen } from '$lib/field';
  import { formatDuration, nameSpeakersPath, recordingStatusLine } from '$lib/field-recordings';
  import { tweetBadge } from '$lib/field-tweets';
  import { File, Microphone, MusicNotes, Notepad, XLogo } from 'phosphor-svelte';
  import { LYRICS_LABELS, songAttribution } from '$lib/field-songs';
  import UnnamedSpeakersBadge from './UnnamedSpeakersBadge.svelte';

  let { item, selected = false, onSelect } = $props();

  const kindLabel = { file: 'File', note: 'Note', recording: 'Recording', tweet: 'Tweet', song: 'Song' };
  // A song names its suggester as well as whoever added it.
  const broughtBy = $derived(
    item.kind === 'song' ? songAttribution(item) : item.kind !== 'note' ? item.uploader_name : null
  );
</script>

<!-- The whole card selects the item through a button laid under its content;
     the content lets clicks through to it, except the "to name" badge, which
     is its own link (a link can't sit inside a button). -->
<div class="group relative" data-testid="field-item">
  <button
    onclick={() => onSelect(item.key)}
    aria-label={item.title}
    aria-current={selected ? 'true' : undefined}
    class="absolute inset-0 z-0 w-full rounded-xl text-left focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
  ></button>
  <Card.Root
    class="pointer-events-none relative transition-colors group-hover:border-primary/50 {selected
      ? 'border-primary ring-1 ring-primary'
      : ''}">
    <Card.Content class="p-4">
      <div class="flex items-start gap-3">
        {#if item.kind === 'file'}
          <File class="size-5 text-muted-foreground shrink-0 mt-0.5" weight="duotone" />
        {:else if item.kind === 'recording'}
          <Microphone class="size-5 text-muted-foreground shrink-0 mt-0.5" weight="duotone" />
        {:else if item.kind === 'tweet'}
          <XLogo class="size-5 text-muted-foreground shrink-0 mt-0.5" weight="duotone" />
        {:else if item.kind === 'song'}
          <MusicNotes class="size-5 text-muted-foreground shrink-0 mt-0.5" weight="duotone" />
        {:else}
          <Notepad class="size-5 text-muted-foreground shrink-0 mt-0.5" weight="duotone" />
        {/if}
        <div class="flex-1 min-w-0">
          <div class="flex items-center gap-2">
            <h3 class="font-semibold truncate flex-1 min-w-0">{item.title}</h3>
            {#if item.kind === 'recording' && item.status === 'ready'}
              <UnnamedSpeakersBadge
                count={item.unnamed_speakers}
                size="md"
                href={nameSpeakersPath(item.show_url)}
                class="pointer-events-auto" />
            {/if}
            {#if item.kind === 'song' && item.lyrics_state === 'missing'}
              <span
                class="shrink-0 rounded-full bg-muted px-2 py-0.5 text-xs text-muted-foreground"
                data-testid="field-song-no-lyrics">{LYRICS_LABELS.missing}</span>
            {/if}
          </div>
          {#if item.summary_short}
            <!-- The house's few-word gist; the sentence is on hover until the layout is reworked. -->
            <p
              class="text-sm truncate"
              title={item.summary_long || item.summary_short}
              data-testid="field-item-summary">
              {item.summary_short}
            </p>
            {#if item.summary_freshness === 'stale'}
              <p class="text-xs text-muted-foreground" data-testid="field-item-summary-freshness">
                Summary out of date
              </p>
            {/if}
          {/if}
          {#if item.kind === 'recording'}
            <p
              class="text-sm line-clamp-2 mt-1 {item.status === 'rejected' || item.status === 'failed'
                ? 'text-destructive'
                : 'text-muted-foreground'}"
              data-testid="field-recording-line">
              {recordingStatusLine(item)}
            </p>
          {:else if item.kind === 'file' && item.note}
            <p class="text-sm text-muted-foreground line-clamp-2 mt-1">{item.note}</p>
          {:else if item.kind === 'note' && item.summary}
            <p class="text-sm text-muted-foreground line-clamp-2 mt-1">{item.summary}</p>
          {:else if item.kind === 'song'}
            <p class="text-sm text-muted-foreground truncate">
              {[item.artist, item.shared_for_name ? `for ${item.shared_for_name}` : null].filter(Boolean).join(' · ')}
            </p>
            {#if item.note}<p class="text-sm text-muted-foreground line-clamp-2 mt-1">{item.note}</p>{/if}
          {:else if item.kind === 'tweet'}
            <p class="text-sm text-muted-foreground truncate" data-testid="field-tweet-author">
              {item.author_name}
              {#if tweetBadge(item.kinds)}
                <span
                  class="ml-1 inline-flex items-center rounded-full bg-muted px-1.5 py-0.5 text-[10px] uppercase tracking-wide"
                  >{tweetBadge(item.kinds)}</span>
              {/if}
            </p>
            <p class="text-sm text-muted-foreground line-clamp-2 mt-1">{item.text}</p>
          {/if}
          <p class="text-xs text-muted-foreground mt-2">
            {kindLabel[item.kind]}
            {#if item.kind === 'recording' && item.duration_ms}· {formatDuration(item.duration_ms)}{/if}
            {#if broughtBy}· {broughtBy}{/if}
            {#if item.kind === 'note' && item.editor_name}· {item.editor_name}{/if}
            · {formatWhen(item.dated_at || item.recorded_at || item.created_at)}
          </p>
          {#if item.tags?.length}
            <p class="text-xs text-muted-foreground mt-1" data-testid="field-item-tags">
              {item.tags.join(' · ')}
            </p>
          {/if}
        </div>
      </div>
    </Card.Content>
  </Card.Root>
</div>
