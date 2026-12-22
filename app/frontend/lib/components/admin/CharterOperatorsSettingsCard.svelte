<script>
  import { page } from '@inertiajs/svelte';
  import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '$lib/components/shadcn/card';
  import { Label } from '$lib/components/shadcn/label';

  // Who operates this house's host: the list the Resident Charter's clause 2
  // promises beside it on /charter. Each house names its own.
  let { form } = $props();
</script>

<Card>
  <CardHeader>
    <CardTitle>Resident Charter: operators</CardTitle>
    <CardDescription>
      The <a href="/charter" class="underline underline-offset-4">Resident Charter</a> tells residents that the people who
      can reach the host their home runs on are listed beside it. One per line: a name and what they can reach, such as "Ada
      Lovelace: owns the host; site administrator". The page shows the day this list last changed. Blank says nobody has
      been listed.
    </CardDescription>
  </CardHeader>
  <CardContent class="space-y-2">
    <Label for="charter_operators">Operators of this host</Label>
    <textarea
      id="charter_operators"
      rows="4"
      class="w-full rounded-md border bg-background px-3 py-2 text-sm"
      bind:value={form.charter_operators}></textarea>
    {#if $page.props.errors?.charter_operators}
      <p class="text-sm text-destructive">{$page.props.errors.charter_operators.join(', ')}</p>
    {/if}
  </CardContent>
</Card>
