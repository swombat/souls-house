<script>
  import { router } from '@inertiajs/svelte';
  import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '$lib/components/shadcn/card/index.js';
  import AdminAccountSwitch from './AdminAccountSwitch.svelte';

  // Whether this account's people may link phone numbers and place calls
  // (PhoneCall.available_to?).
  let { account } = $props();

  function setPhoneCalls(enabled) {
    router.patch(`/admin/accounts/${account.id}/phone_calls`, { account: { phone_calls_enabled: enabled } });
  }
</script>

<Card class="mb-8">
  <CardHeader>
    <CardTitle>Phone calls</CardTitle>
    <CardDescription>
      People in this account can link their own phone numbers and place test calls, paid by the house's Twilio account.
      Off for every account until turned on here; Settings has a switch that stops calls for the whole house.
    </CardDescription>
  </CardHeader>
  <CardContent>
    <AdminAccountSwitch
      id={`phone-calls-${account.id}`}
      label="Allow phone calls"
      checked={account.phone_calls_enabled}
      onCheckedChange={setPhoneCalls}>
      Limits per day: 12 calls a person, 5 to one number, 60 for the whole house.
    </AdminAccountSwitch>
  </CardContent>
</Card>
