<script>
  import { formatTime } from '$lib/utils';
  import { siteName } from '$lib/branding';
  import { isInAppPath, parseSystemNotice } from '$lib/system-notice.js';

  let { message } = $props();

  let lines = $derived(parseSystemNotice(message.content));
</script>

<!-- A platform notice (for example a model change or commitment due): not a resident's or a person's message. -->
<div class="flex justify-center px-2" data-testid="system-notice">
  <p
    class="max-w-[90%] md:max-w-[70%] text-center text-xs text-muted-foreground leading-relaxed [overflow-wrap:anywhere]">
    <span class="whitespace-nowrap mr-1.5"
      ><span class="font-medium text-foreground/70">{message.author_name || $siteName}</span>
      <time class="text-muted-foreground/70" datetime={message.created_at}>· {formatTime(message.created_at)}</time
      ></span>
    <span
      >{#each lines as tokens, lineIndex}{#if lineIndex > 0}<br />{'\n'}{/if}{#each tokens as token}{#if token.type === 'strong'}<strong
              class="font-semibold text-foreground/80">{token.text}</strong
            >{:else if token.type === 'code'}<code
              class="rounded bg-muted px-1 py-0.5 font-mono text-[11px] text-foreground/80">{token.text}</code
            >{:else if token.type === 'link'}<a class="underline hover:text-foreground" href={token.href}
              >{token.label}</a
            >{:else}{token.text}{/if}{/each}{/each}</span>
    {#if isInAppPath(message.notice_link?.path)}
      <a class="ml-1 underline hover:text-foreground" href={message.notice_link.path}>{message.notice_link.label}</a>
    {/if}
  </p>
</div>
