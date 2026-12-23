<script>
  import { router } from '@inertiajs/svelte';
  import { useSync } from '$lib/use-sync';
  import { Button } from '$lib/components/shadcn/button';
  import { Label } from '$lib/components/shadcn/label';
  import { Switch } from '$lib/components/shadcn/switch';
  import FeatureToggleSettingsCard from '$lib/components/admin/FeatureToggleSettingsCard.svelte';
  import SiteIdentitySettingsCard from '$lib/components/admin/SiteIdentitySettingsCard.svelte';
  import FollowThroughSettingsCard from '$lib/components/admin/FollowThroughSettingsCard.svelte';
  import SiteAnnouncementsSettingsCard from '$lib/components/admin/SiteAnnouncementsSettingsCard.svelte';
  import BackupsNeverRemovedSettingsCard from '$lib/components/admin/BackupsNeverRemovedSettingsCard.svelte';
  import ReflexesSettingsCard from '$lib/components/admin/ReflexesSettingsCard.svelte';
  import VoiceModeSettingsCard from '$lib/components/admin/VoiceModeSettingsCard.svelte';
  import SpeechEngineSettingsCard from '$lib/components/admin/SpeechEngineSettingsCard.svelte';
  import CompanionDownloadSettingsCard from '$lib/components/admin/CompanionDownloadSettingsCard.svelte';
  import PhoneAppSettingsCard from '$lib/components/admin/PhoneAppSettingsCard.svelte';
  import CharterOperatorsSettingsCard from '$lib/components/admin/CharterOperatorsSettingsCard.svelte';
  import StalledSweepSettingsCard from '$lib/components/admin/StalledSweepSettingsCard.svelte';
  import VmBirthSettingsCard from '$lib/components/admin/VmBirthSettingsCard.svelte';
  import SpareServersSettingsCard from '$lib/components/admin/SpareServersSettingsCard.svelte';
  import BillingSettingsCard from '$lib/components/admin/BillingSettingsCard.svelte';
  import PaidFallbackSettingsCard from '$lib/components/admin/PaidFallbackSettingsCard.svelte';
  import FieldOcrSettingsCard from '$lib/components/admin/FieldOcrSettingsCard.svelte';
  import LocalTranscriptionSettingsCard from '$lib/components/admin/LocalTranscriptionSettingsCard.svelte';
  import FieldTweetsSettingsCard from '$lib/components/admin/FieldTweetsSettingsCard.svelte';

  let {
    setting = {},
    follow_through_residents = [],
    site_announcement_residents = [],
    backup_never_removed_residents = [],
    stalled_sweep_accounts = [],
    vm_births = {},
    spare_servers = {},
    billing = {},
    field_ocr = {},
    local_transcription = {},
    field_tweets = {},
  } = $props();

  useSync({ 'Setting:all': 'setting' });

  let form = $state({ ...setting });
  let witnessChange = $state(null);
  let followThroughPicked = $state(follow_through_residents.filter((r) => r.follow_through).map((r) => r.id));
  let siteAnnouncementsPicked = $state(
    site_announcement_residents.filter((r) => r.can_post_site_announcements).map((r) => r.id)
  );
  let backupsNeverRemovedPicked = $state(
    backup_never_removed_residents.filter((r) => r.backup_never_removed).map((r) => r.id)
  );
  let stalledSweepAccounts = $state(stalled_sweep_accounts.filter((a) => a.enabled).map((a) => a.id));
  let logoFile = $state(null);
  let submitting = $state(false);
  // Counts successful saves, so cards that compare saved values can re-read.
  let saves = $state(0);

  function handleLogoChange(e) {
    logoFile = e.target.files?.[0] || null;
  }

  function handleSubmit() {
    if (submitting) return;
    submitting = true;

    const formData = new FormData();
    formData.append('setting[site_name]', form.site_name);
    formData.append('setting[contact_email]', form.contact_email ?? '');
    formData.append('setting[allow_signups]', form.allow_signups);
    formData.append('setting[max_accounts]', form.max_accounts ?? 30);
    formData.append('setting[allow_chats]', form.allow_chats);
    formData.append('setting[allow_agents]', form.allow_agents);
    formData.append('setting[show_usage_in_chat]', form.show_usage_in_chat);
    formData.append('setting[safeguard_conversations_enabled]', form.safeguard_conversations_enabled ?? false);
    formData.append('setting[phone_calls_enabled]', form.phone_calls_enabled ?? true);
    formData.append('setting[reflexes_scope]', form.reflexes_scope ?? 'disabled');
    formData.append('setting[voice_mode_scope]', form.voice_mode_scope ?? 'account_choice');
    formData.append('setting[speech_engine_scope]', form.speech_engine_scope ?? 'disabled');
    formData.append('setting[ios_app_url]', form.ios_app_url ?? '');
    formData.append('setting[charter_operators]', form.charter_operators ?? '');
    formData.append('setting[android_app_url]', form.android_app_url ?? '');
    formData.append('setting[companion_mac_download_url]', form.companion_mac_download_url ?? '');
    formData.append('setting[companion_mac_early_download_url]', form.companion_mac_early_download_url ?? '');
    formData.append('setting[companion_mac_early_download_sha256]', form.companion_mac_early_download_sha256 ?? '');
    for (const arch of ['installer', 'amd64', 'arm64']) {
      for (const field of ['url', 'sha256']) {
        const key = `companion_linux_${arch}_download_${field}`;
        formData.append(`setting[${key}]`, form[key] ?? '');
      }
    }
    for (const arch of ['amd64', 'arm64']) {
      for (const field of ['url', 'sha256']) {
        const key = `companion_windows_${arch}_download_${field}`;
        formData.append(`setting[${key}]`, form[key] ?? '');
      }
    }
    formData.append('setting[follow_through_scope]', form.follow_through_scope ?? 'off');
    formData.append('setting[stalled_sweep_minutes]', form.stalled_sweep_minutes ?? 0);
    formData.append('setting[stalled_sweep_wake]', form.stalled_sweep_wake ?? false);
    formData.append('setting[new_residents_on_vm]', form.new_residents_on_vm ?? false);
    formData.append('setting[vm_resident_limit]', form.vm_resident_limit ?? 0);
    for (const key of ['spare_server_limit', 'spare_cx23_target', 'spare_cx33_target', 'spare_cx43_target']) {
      formData.append(`setting[${key}]`, form[key] ?? 0);
    }
    formData.append('setting[billing_enabled]', form.billing_enabled ?? false);
    formData.append('setting[free_trial_enabled]', form.free_trial_enabled ?? true);
    formData.append('setting[paid_fallback_enabled]', form.paid_fallback_enabled ?? false);
    if (witnessChange !== null) formData.append('setting[resident_witness_enabled]', witnessChange);
    formData.append('setting[field_ocr_enabled]', form.field_ocr_enabled ?? false);
    formData.append('setting[local_transcription_enabled]', form.local_transcription_enabled ?? true);
    formData.append('setting[field_ocr_daily_usd_ceiling]', form.field_ocr_daily_usd_ceiling ?? 1);
    formData.append('setting[field_tweets_enabled]', form.field_tweets_enabled ?? false);
    formData.append('setting[field_tweets_site_monthly_usd_ceiling]', form.field_tweets_site_monthly_usd_ceiling ?? 0);
    formData.append(
      'setting[field_tweets_account_monthly_usd_ceiling]',
      form.field_tweets_account_monthly_usd_ceiling ?? 1
    );
    formData.append(
      'setting[field_tweets_partners_monthly_usd_ceiling]',
      form.field_tweets_partners_monthly_usd_ceiling ?? 5
    );
    formData.append(
      'setting[field_tweets_colleagues_monthly_usd_ceiling]',
      form.field_tweets_colleagues_monthly_usd_ceiling ?? 10
    );
    formData.append('setting[field_tweets_daily_import_cap]', form.field_tweets_daily_import_cap ?? 50);
    formData.append('setting[field_tweets_poll_minutes]', form.field_tweets_poll_minutes ?? 15);
    if (form.field_tweets_resume_house) formData.append('setting[field_tweets_resume_house]', 'true');
    formData.append('setting[follow_through_resident_ids][]', '');
    for (const id of followThroughPicked) formData.append('setting[follow_through_resident_ids][]', id);
    formData.append('setting[site_announcement_resident_ids][]', '');
    for (const id of siteAnnouncementsPicked) formData.append('setting[site_announcement_resident_ids][]', id);
    formData.append('setting[backup_never_removed_resident_ids][]', '');
    for (const id of backupsNeverRemovedPicked) formData.append('setting[backup_never_removed_resident_ids][]', id);
    formData.append('setting[stalled_sweep_account_ids][]', '');
    for (const id of stalledSweepAccounts) formData.append('setting[stalled_sweep_account_ids][]', id);

    if (logoFile) {
      formData.append('setting[logo]', logoFile);
    }

    router.patch('/admin/settings', formData, {
      onSuccess: () => {
        witnessChange = null;
        saves += 1;
      },
      onFinish: () => {
        submitting = false;
        logoFile = null;
      },
    });
  }

  function handleRemoveLogo() {
    if (!confirm('Remove the site logo?')) return;

    const formData = new FormData();
    formData.append('setting[remove_logo]', 'true');

    router.patch('/admin/settings', formData);
  }
</script>

<div class="p-8 max-w-4xl mx-auto">
  <h1 class="text-3xl font-bold mb-2">Site Settings</h1>
  <p class="text-muted-foreground mb-8">Configure global site settings and feature toggles</p>

  <form
    onsubmit={(e) => {
      e.preventDefault();
      handleSubmit();
    }}>
    <div class="space-y-6">
      <SiteIdentitySettingsCard
        {setting}
        {form}
        {logoFile}
        onLogoChange={handleLogoChange}
        onRemoveLogo={handleRemoveLogo} />
      <FeatureToggleSettingsCard {form} />

      <div class="flex items-center justify-between gap-4 rounded-lg border p-6">
        <div class="space-y-1">
          <Label id="resident-witness-label" for="resident_witness_enabled">Resident file witness service</Label>
          <p id="resident-witness-description" class="text-sm text-muted-foreground">
            Allows hosted runtimes to submit witness digests and retrieve their proofs. Turning this off pauses
            submissions, calendar processing and proof retrieval. Turning it on does not enroll any files.
          </p>
        </div>
        <Switch
          id="resident_witness_enabled"
          aria-labelledby="resident-witness-label"
          aria-describedby="resident-witness-description"
          checked={witnessChange ?? setting.resident_witness_enabled}
          disabled={submitting}
          onCheckedChange={(checked) => (witnessChange = checked)} />
      </div>

      <div class="rounded-lg border p-6 space-y-2">
        <label for="max_accounts" class="font-medium">Maximum accounts</label>
        <input
          id="max_accounts"
          class="block h-10 w-28 rounded-md border bg-background px-3"
          type="number"
          min="0"
          step="1"
          required
          bind:value={form.max_accounts} />
        <p class="text-sm text-muted-foreground">
          Counts all personal and team accounts, including disabled accounts. At the limit, new signups and account
          creation close for everyone except site admins. Existing accounts keep working. Set 0 to close admission.
        </p>
      </div>

      <FollowThroughSettingsCard {form} residents={follow_through_residents} bind:picked={followThroughPicked} />
      <SiteAnnouncementsSettingsCard residents={site_announcement_residents} bind:picked={siteAnnouncementsPicked} />
      <ReflexesSettingsCard {form} />
      <VoiceModeSettingsCard {form} />
      <SpeechEngineSettingsCard {form} />
      <CompanionDownloadSettingsCard {form} {saves} />
      <PhoneAppSettingsCard {form} />
      <CharterOperatorsSettingsCard {form} />
      <StalledSweepSettingsCard {form} accounts={stalled_sweep_accounts} bind:picked={stalledSweepAccounts} />

      <VmBirthSettingsCard {form} status={vm_births} />
      <SpareServersSettingsCard {form} status={spare_servers} />

      <BackupsNeverRemovedSettingsCard
        residents={backup_never_removed_residents}
        bind:picked={backupsNeverRemovedPicked} />

      <BillingSettingsCard {form} status={billing} />

      <PaidFallbackSettingsCard {form} />

      <FieldOcrSettingsCard {form} status={field_ocr} />
      <LocalTranscriptionSettingsCard {form} status={local_transcription} />

      <FieldTweetsSettingsCard {form} status={field_tweets} />

      <div class="flex justify-end">
        <Button type="submit" disabled={submitting}>
          {submitting ? 'Saving...' : 'Save Settings'}
        </Button>
      </div>
    </div>
  </form>
</div>
