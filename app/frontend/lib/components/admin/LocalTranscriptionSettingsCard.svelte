<script>
  import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '$lib/components/shadcn/card';
  import { Switch } from '$lib/components/shadcn/switch';

  let { form, status = {} } = $props();
</script>

<Card>
  <CardHeader>
    <CardTitle>Transcribing calls in the house</CardTitle>
    <CardDescription>
      When this is on, a Field recording of a computer call (stereo, with each side of the call on its own channel) in
      English is transcribed on the house's own server instead of by ElevenLabs Scribe. Nothing leaves the house and
      ElevenLabs isn't paid for it; the recording still counts against the account's transcription allowance. Rooms,
      other languages and anything the house's transcriber can't finish go to Scribe as before. Speakers in these
      transcripts aren't used for voiceprints yet.
    </CardDescription>
  </CardHeader>
  <CardContent class="space-y-2">
    <label class="flex items-center gap-3">
      <Switch
        aria-label="Transcribe calls in the house"
        checked={form.local_transcription_enabled !== false}
        onCheckedChange={(on) => (form.local_transcription_enabled = on)} />
      <span class="font-medium">Transcribe calls in the house</span>
    </label>
    <p class="text-sm text-muted-foreground" data-testid="local-transcription-status">
      {#if status.configured}
        The house's transcriber is set up.
      {:else}
        The house's transcriber isn't set up on this server, so every recording goes to Scribe whatever this says.
      {/if}
    </p>
  </CardContent>
</Card>
