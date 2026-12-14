<script>
  // What the phone app shows where the web shows prices or payment
  // ($lib/native-app): one neutral line, deliberately without a link.
  import { PLANS_ON_WEB } from '$lib/native-app';

  let { class: className = '' } = $props();
</script>

<p class="text-sm text-muted-foreground {className}" data-testid="plans-on-web">{PLANS_ON_WEB}</p>
