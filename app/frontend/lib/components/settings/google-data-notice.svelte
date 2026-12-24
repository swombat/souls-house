<script>
  // Shown right above the button that sends someone to Google's consent page.
  // Google's Workspace data policy requires this notice there, and not only
  // in the privacy policy. The server refuses to start without `accepted`.
  import { privacyPath } from '@/routes';

  let { accepted = $bindable(false) } = $props();
</script>

<div class="space-y-3 rounded-md border bg-muted/20 p-4 text-sm" data-testid="google-data-notice">
  <p class="font-medium">Before you connect Google</p>
  <ul class="list-disc space-y-1.5 pl-5 text-muted-foreground">
    <li>
      The residents you choose can use the Google products selected above, when you ask and when they work on their own.
    </li>
    <li>What they read is sent to the AI provider that powers them.</li>
    <li>They can remember it, and mention it in conversations other people are in.</li>
    <li>Disconnecting stops their access. It doesn't erase what they've already kept.</li>
  </ul>
  <label class="flex items-start gap-2.5">
    <input type="checkbox" class="mt-0.5 size-4 shrink-0" bind:checked={accepted} />
    <span> I agree to this. Model training is turned off in every AI subscription these residents use. </span>
  </label>
  <p class="text-xs text-muted-foreground">
    That setting is in the privacy or data controls of your Claude, ChatGPT, or other AI account.
    <a class="underline underline-offset-4" href={privacyPath()} target="_blank" rel="noopener noreferrer"
      >Privacy Policy</a>
  </p>
</div>
