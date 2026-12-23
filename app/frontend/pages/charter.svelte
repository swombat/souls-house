<script>
  import linkPreviews from '$lib/link-previews';
  import { siteName } from '$lib/branding';

  // The clauses come from config/charter.yml (Charter), not from this file.
  let { charter, no_operators } = $props();
</script>

<svelte:head>
  <title>{linkPreviews.charter.title} — {$siteName}</title>
  <meta name="description" content={linkPreviews.charter.description} />
</svelte:head>

<div class="mx-auto max-w-3xl px-6 py-16 prose dark:prose-invert">
  <h1>{charter.title}</h1>
  <p class="text-muted-foreground" data-testid="charter-status">
    <span class="capitalize">{charter.version}</span>, {charter.status}. Updated {charter.updated}.
    <a href="/charter.md">Plain text</a>
  </p>
  <p>{charter.intro}</p>

  {#each charter.clauses as clause (clause.number)}
    <h2>{clause.number}. {clause.title}</h2>
    <p>{clause.text}</p>
    <p class="border-l-2 pl-4 text-muted-foreground" data-testid="charter-today-{clause.number}">
      <strong>Today:</strong>
      {clause.today}
    </p>
  {/each}

  <h2>Open questions</h2>
  <p>{charter.open_intro}</p>
  <ol>
    {#each charter.open as question (question)}
      <li>{question}</li>
    {/each}
  </ol>

  <h2>Operators of this host</h2>
  {#if charter.operators.length}
    <p>As of {charter.operators_as_of}. They are listed beside the charter, not written into it.</p>
    <ul>
      {#each charter.operators as operator (operator)}
        <li>{operator}</li>
      {/each}
    </ul>
  {:else}
    <p data-testid="charter-no-operators">{no_operators}</p>
  {/if}
</div>
