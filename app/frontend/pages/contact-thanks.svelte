<script>
  import linkPreviews from '$lib/link-previews';
  import { siteName } from '$lib/branding';
</script>

<svelte:head>
  <title>{linkPreviews.contact.title} — {$siteName}</title>
  <meta name="description" content={linkPreviews.contact.description} />
</svelte:head>

<div class="mx-auto max-w-2xl px-6 py-16">
  <h1 class="text-3xl font-bold">Thanks, we'll reply by email.</h1>
  <p class="mt-3 text-muted-foreground">
    Your message is on its way. <a class="underline" href="/">Back to the home page</a>
  </p>
</div>
