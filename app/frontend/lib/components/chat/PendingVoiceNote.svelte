<script>
  // A voice note whose recording has stopped, standing where its message will
  // be until the words come back (eVNGPe). It says what is still happening.
  import { Microphone } from 'phosphor-svelte';
  import { formatElapsed } from '$lib/mic-recorder';

  let { note } = $props();
</script>

<div class="flex justify-end" data-testid="pending-voice-note" role="status">
  <div class="flex items-center gap-2 rounded-xl border border-border bg-muted/50 px-4 py-3 text-sm">
    <Microphone size={16} class="text-muted-foreground" />
    <span>Voice note, {formatElapsed(note.durationMs)}</span>
    <span class="text-muted-foreground">· writing it down</span>
  </div>
</div>
