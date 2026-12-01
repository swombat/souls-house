<script>
  import { Link } from '@inertiajs/svelte';
  import SignupForm from '$lib/components/forms/SignupForm.svelte';
  import Logo from '$lib/components/misc/SiteLogo.svelte';
  import AuthLayout from '../../layouts/AuthLayout.svelte';

  let {
    billing_open: billingOpen = false,
    free_trial_enabled: freeTrialEnabled = false,
    small_purchasable: smallPurchasable = false,
  } = $props();
</script>

<AuthLayout>
  <div class="flex flex-col h-screen w-full items-center justify-center px-4">
    <Link href="/" class="mb-8">
      <Logo class="h-8 w-48" />
    </Link>
    <SignupForm {billingOpen} {freeTrialEnabled} {smallPurchasable} />
  </div>
</AuthLayout>
