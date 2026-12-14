<script>
  // What the phone app shows where the web shows prices or payment
  // ($lib/native-app): one neutral line, deliberately without a link.
  import { plansOnWeb } from '$lib/native-app';
  import { siteName } from '$lib/branding';

  let { class: className = '' } = $props();
</script>

<p class="text-sm text-muted-foreground {className}" data-testid="plans-on-web">{plansOnWeb($siteName)}</p>
