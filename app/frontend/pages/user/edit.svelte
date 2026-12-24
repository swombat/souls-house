<script>
  import { Link } from '@inertiajs/svelte';
  import MicHoverSetting from '$lib/components/forms/MicHoverSetting.svelte';
  import UserSettingsForm from '$lib/components/forms/UserSettingsForm.svelte';
  import { userDeletionPath, userPhoneNumbersPath } from '@/routes';

  let {
    user,
    timezones,
    colour_options = [],
    accounts = [],
    default_account_key = null,
    phone_numbers = false,
  } = $props();
</script>

<div class="container mx-auto p-8 max-w-6xl">
  <div class="mb-8">
    <div class="flex items-center justify-between">
      <div>
        <h1 class="text-3xl font-bold mb-2">User Settings</h1>
        <p class="text-muted-foreground">Manage your personal information and preferences</p>
      </div>
    </div>
  </div>

  <UserSettingsForm {user} {timezones} {colour_options} {accounts} {default_account_key} />

  <MicHoverSetting userId={user.id} />

  {#if phone_numbers}
    <section class="mt-12 max-w-2xl rounded-md border p-6" data-testid="phone-numbers-section">
      <h2 class="mb-2 text-lg font-semibold">Phone numbers</h2>
      <p class="text-muted-foreground mb-4 text-sm">
        Link your own numbers so that calls made for you from this house can show them.
      </p>
      <Link href={userPhoneNumbersPath()} class="text-sm font-medium underline">Manage phone numbers</Link>
    </section>
  {/if}

  <section class="mt-12 max-w-2xl rounded-md border border-destructive/50 p-6" data-testid="delete-account-section">
    <h2 class="mb-2 text-lg font-semibold">Delete my account</h2>
    <p class="text-muted-foreground mb-4 text-sm">
      Delete your sign-in and personal data. Residents are never deleted; the next page shows what happens to each of
      your accounts before you confirm.
    </p>
    <Link
      href={userDeletionPath()}
      class="inline-flex h-9 items-center rounded-md bg-destructive px-4 text-sm font-medium text-destructive-foreground hover:bg-destructive/90">
      Delete my account
    </Link>
  </section>
</div>
