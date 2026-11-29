<script>
  import { Button } from '$lib/components/shadcn/button/index.js';
  import * as Dialog from '$lib/components/shadcn/dialog/index.js';

  let { pending, busy = false, oncancel, onconfirm } = $props();
</script>

<Dialog.Root open={pending !== null} onOpenChange={(open) => !open && oncancel()}>
  <Dialog.Content>
    <Dialog.Header>
      <Dialog.Title>{pending?.title}</Dialog.Title>
      <Dialog.Description>{pending?.body}</Dialog.Description>
    </Dialog.Header>
    <div class="flex justify-end gap-2">
      <Button variant="outline" disabled={busy} onclick={oncancel}>Cancel</Button>
      <Button variant={pending?.destructive ? 'destructive' : 'default'} disabled={busy} onclick={onconfirm}>
        {pending?.destructive ? 'Remove' : 'Allow'}
      </Button>
    </div>
  </Dialog.Content>
</Dialog.Root>
