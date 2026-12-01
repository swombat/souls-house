<script>
  import Form from './Form.svelte';
  import Input from '$lib/components/shadcn/input/input.svelte';
  import Label from '$lib/components/shadcn/label/label.svelte';
  import { Link, page } from '@inertiajs/svelte';
  import { signupPath, loginPath } from '@/routes';
  import { billingNumbers } from '$lib/billing-numbers';
  import { trialShown } from '$lib/pricing';
  import { Info } from 'phosphor-svelte';

  let { onCancel, onSuccess, billingOpen = false, freeTrialEnabled = false, smallPurchasable = false } = $props();

  let signupData = $state({
    email_address: '',
  });

  const showTrial = $derived(trialShown({ billingOpen, freeTrialEnabled, smallPurchasable, user: null, trial: null }));
  const trialDays = $derived(billingNumbers($page.props).trialDays);
</script>

<Form
  action={signupPath()}
  method="post"
  data={() => signupData}
  title="Sign up"
  description="Enter your email to create an account. We'll send you a confirmation link."
  submitLabel="Create Account"
  submitLabelProcessing="Creating account..."
  showCancel={false}
  narrow
  {onCancel}
  {onSuccess}>
  <div>
    <Label for="email_address">Email</Label>
    <Input id="email_address" type="email" placeholder="m@example.com" required bind:value={signupData.email_address} />
  </div>

  <!-- Subtle account creation notice -->
  <div
    class="rounded-lg bg-muted/50 p-3 text-xs leading-relaxed text-muted-foreground"
    data-testid={showTrial && trialDays ? 'signup-trial-note' : 'signup-house-note'}>
    <div class="flex gap-2">
      <Info size={14} class="mt-0.5 shrink-0" />
      <span>
        {#if showTrial && trialDays}
          Your first small resident is free for {trialDays} days, no card asked for. Confirm your email and you'll go straight
          to creating them.
        {:else}
          Confirm your email and you'll go straight to creating your first resident.
        {/if}
      </span>
    </div>
  </div>

  <div class="text-center text-sm">
    Already have an account?
    <Link href={loginPath()} class="underline">Log in</Link>
  </div>
</Form>
