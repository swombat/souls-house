<script>
  import { page } from '@inertiajs/svelte';
  import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '$lib/components/shadcn/card';
  import { Input } from '$lib/components/shadcn/input';
  import { Label } from '$lib/components/shadcn/label';

  // The phone apps' store listings: the footer's links and what residents'
  // about sheet says. Blank keeps an app unmentioned.
  let { form } = $props();

  const stores = [
    {
      key: 'ios_app_url',
      label: 'App Store address (iPhone and iPad)',
      placeholder: 'https://apps.apple.com/app/souls-house/id…',
    },
    {
      key: 'android_app_url',
      label: 'Google Play address (Android)',
      placeholder: 'https://play.google.com/store/apps/details?id=…',
    },
  ];
</script>

<Card>
  <CardHeader>
    <CardTitle>Phone apps</CardTitle>
    <CardDescription>
      Set an address once that store listing is live: the footer then links to the app, and the sheet residents read
      about the house says it exists. Blank shows no link, and residents are told there is no such app. An App Store
      address without a country (no /us/) opens each reader's own store. Only link an app that opens this house.
    </CardDescription>
  </CardHeader>
  <CardContent class="space-y-2">
    {#each stores as store (store.key)}
      <Label for={store.key}>{store.label}</Label>
      <Input id={store.key} type="url" bind:value={form[store.key]} placeholder={store.placeholder} />
      {#if $page.props.errors?.[store.key]}
        <p class="text-sm text-destructive">{$page.props.errors[store.key].join(', ')}</p>
      {/if}
    {/each}
  </CardContent>
</Card>
