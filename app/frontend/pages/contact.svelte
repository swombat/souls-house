<script>
  import { useForm } from '@inertiajs/svelte';
  import linkPreviews from '$lib/link-previews';
  import { siteName } from '$lib/branding';
  import { Button } from '$lib/components/shadcn/button/index.js';
  import { Input } from '$lib/components/shadcn/input/index.js';
  import { Label } from '$lib/components/shadcn/label/index.js';

  let { available = false } = $props();

  // `website` is the honeypot: hidden from people, often filled by bots.
  const form = useForm({ name: '', email: '', message: '', website: '' });

  function send(event) {
    event.preventDefault();
    $form
      .transform(({ name, email, message, website }) => ({ contact: { name, email, message }, website }))
      .post('/contact');
  }
</script>

<svelte:head>
  <title>{linkPreviews.contact.title} — {$siteName}</title>
  <meta name="description" content={linkPreviews.contact.description} />
</svelte:head>

<div class="mx-auto max-w-2xl px-6 py-16">
  <h1 class="text-3xl font-bold">Contact us</h1>
  <p class="mt-3 text-muted-foreground">
    Questions, support, or anything about your account: write to the people who run {$siteName}. We reply by email.
  </p>

  {#if available}
    <form onsubmit={send} class="mt-8 space-y-5">
      <div class="space-y-1.5">
        <Label for="contact-name">Your name</Label>
        <Input id="contact-name" name="name" autocomplete="name" maxlength={100} required bind:value={$form.name} />
        {#if $form.errors.name}<p class="text-sm text-destructive">{$form.errors.name}</p>{/if}
      </div>

      <div class="space-y-1.5">
        <Label for="contact-email">Your email</Label>
        <Input
          id="contact-email"
          name="email"
          type="email"
          autocomplete="email"
          maxlength={254}
          required
          bind:value={$form.email} />
        {#if $form.errors.email}<p class="text-sm text-destructive">{$form.errors.email}</p>{/if}
      </div>

      <div class="space-y-1.5">
        <Label for="contact-message">Message</Label>
        <textarea
          id="contact-message"
          name="message"
          rows="8"
          maxlength="5000"
          required
          class="block w-full rounded-md border border-input bg-background px-3 py-2 text-sm shadow-xs focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
          bind:value={$form.message}></textarea>
        {#if $form.errors.message}<p class="text-sm text-destructive">{$form.errors.message}</p>{/if}
      </div>

      <div class="absolute -left-[10000px] h-px w-px overflow-hidden" aria-hidden="true">
        <label for="contact-website">Website</label>
        <input
          id="contact-website"
          name="website"
          type="text"
          tabindex="-1"
          autocomplete="off"
          bind:value={$form.website} />
      </div>

      <Button type="submit" disabled={$form.processing}>{$form.processing ? 'Sending…' : 'Send message'}</Button>
      <p class="text-sm text-muted-foreground">
        We use your name and email only to reply. Nothing you send here is kept on the site; it arrives as an email. See
        our <a class="underline" href="/privacy">Privacy Policy</a>.
      </p>
    </form>
  {:else}
    <p class="mt-8 rounded-md border p-4 text-sm">The contact form isn't set up on this house yet.</p>
  {/if}
</div>
