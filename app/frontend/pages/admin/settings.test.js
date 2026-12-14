import { fireEvent, render, screen, within } from '@testing-library/svelte';
import { router } from '@inertiajs/svelte';
import Settings from './settings.svelte';

vi.mock('$lib/use-sync', () => ({ useSync: vi.fn() }));

test('edits the system account cap and sends it to the admin endpoint', async () => {
  render(Settings, { setting: { site_name: 'Test House', max_accounts: 30 } });
  const input = screen.getByLabelText('Maximum accounts');
  expect(input).toHaveValue(30);
  expect(input).toHaveAttribute('min', '0');
  expect(screen.getByText(/including disabled accounts/)).toBeVisible();
  await fireEvent.input(input, { target: { value: '42' } });
  await fireEvent.submit(input.closest('form'));
  expect(router.patch).toHaveBeenCalled();
  const [url, body] = router.patch.mock.calls.at(-1);
  expect(url).toBe('/admin/settings');
  expect(body.get('setting[max_accounts]')).toBe('42');
});

test('sets the address the public contact form sends to', async () => {
  render(Settings, { setting: { site_name: 'Test House', max_accounts: 30, contact_email: null } });
  const input = screen.getByLabelText('Contact email');
  await fireEvent.input(input, { target: { value: 'operator@example.com' } });
  await fireEvent.submit(input.closest('form'));
  const [, body] = router.patch.mock.calls.at(-1);
  expect(body.get('setting[contact_email]')).toBe('operator@example.com');
});

test('picks follow-through residents from a searchable list', async () => {
  render(Settings, {
    setting: { site_name: 'Test House', max_accounts: 30, follow_through_scope: 'off' },
    follow_through_residents: [
      { id: 'BJZbJx', name: 'Lume', account: 'Daniel', follow_through: true },
      { id: 'AYawJx', name: 'Mira', account: 'Daniel', follow_through: false },
      { id: 'QQqqQQ', name: 'Wing', account: 'Paulina', follow_through: false, paused: true },
    ],
  });
  expect(screen.queryByLabelText('Follow-through for Lume')).toBeNull();
  const scope = screen.getByRole('radiogroup', { name: 'Follow-through scope' });
  await fireEvent.click(within(scope).getByRole('radio', { name: 'Chosen residents' }));
  expect(screen.getByText('1 of 3 chosen')).toBeVisible();
  expect(screen.getByText('(paused)')).toBeVisible();

  await fireEvent.input(screen.getByLabelText('Find a resident'), { target: { value: 'mir' } });
  expect(screen.queryByLabelText('Follow-through for Wing')).toBeNull();
  await fireEvent.click(screen.getByLabelText('Follow-through for Mira'));
  expect(screen.getByText('2 of 3 chosen')).toBeVisible();

  await fireEvent.submit(screen.getByLabelText('Find a resident').closest('form'));
  const [, body] = router.patch.mock.calls.at(-1);
  expect(body.get('setting[follow_through_scope]')).toBe('selected');
  expect(body.getAll('setting[follow_through_resident_ids][]')).toEqual(['', 'BJZbJx', 'AYawJx']);
});

test('switches new residents onto their own server with a cap and shows the exclusions', async () => {
  render(Settings, {
    setting: { site_name: 'Test House', max_accounts: 30, new_residents_on_vm: false, vm_resident_limit: 0 },
    vm_births: { enabled: false, limit: 0, vm_count: 1, procurement_configured: true, birth_refusal: null },
  });
  expect(screen.getByTestId('vm-birth-exclusions')).toHaveTextContent('imported residents');
  expect(screen.getByText(/1 counted now/)).toBeVisible();
  await fireEvent.click(screen.getByLabelText('New residents on their own server'));
  const limit = screen.getByLabelText('Most resident servers at once');
  await fireEvent.input(limit, { target: { value: '2' } });
  await fireEvent.submit(limit.closest('form'));
  const [, body] = router.patch.mock.calls.at(-1);
  expect(body.get('setting[new_residents_on_vm]')).toBe('true');
  expect(body.get('setting[vm_resident_limit]')).toBe('2');
});

test('sets the spare-server cap and targets and shows what is waiting and held', async () => {
  render(Settings, {
    setting: { site_name: 'Test House', max_accounts: 30, spare_server_limit: 0, spare_cx33_target: 0 },
    spare_servers: {
      limit: 0,
      counted: 1,
      types: [{ server_type: 'cx33', waiting: 2, target: 0, held: 1 }],
      servers: [{ public_id: 'cpo-abc', server_type: 'cx33', location: 'nbg1', state: 'provisioned' }],
      project_limit_hit_at: '2026-11-15T22:45:00Z',
    },
  });
  expect(screen.getByTestId('spare-project-limit')).toHaveTextContent(
    'the project has reached its own limit on servers'
  );
  expect(screen.getByTestId('spare-cx33-status')).toHaveTextContent('2 waiting, 1 held or on order.');
  expect(screen.getByTestId('spare-servers-list')).toHaveTextContent('CX33 in nbg1: provisioned');
  const limit = screen.getByLabelText('Most servers held with no resident on them');
  await fireEvent.input(limit, { target: { value: '2' } });
  await fireEvent.input(screen.getByLabelText('CX33 (Medium) to keep spare'), { target: { value: '1' } });
  await fireEvent.submit(limit.closest('form'));
  const [, body] = router.patch.mock.calls.at(-1);
  expect(body.get('setting[spare_server_limit]')).toBe('2');
  expect(body.get('setting[spare_cx33_target]')).toBe('1');
  expect(body.get('setting[spare_cx23_target]')).toBe('0');
});

test('says plainly when the switch is on and births are being refused', () => {
  render(Settings, {
    setting: { site_name: 'Test House', max_accounts: 30, new_residents_on_vm: true, vm_resident_limit: 1 },
    vm_births: { enabled: true, procurement_configured: true, birth_refusal: "that isn't available yet" },
  });
  expect(screen.getByTestId('vm-birth-status')).toHaveTextContent(
    "New residents are being refused: that isn't available yet"
  );
});

test('switches billing on for new accounts and says who pays now', async () => {
  render(Settings, {
    setting: { site_name: 'Test House', max_accounts: 30, billing_enabled: false },
    billing: { accounts_required: 2, payment_open: false, configured: true, test_mode: true },
  });
  expect(screen.getByTestId('billing-status')).toHaveTextContent('2 accounts pay for new residents now.');
  expect(screen.getByTestId('billing-status')).toHaveTextContent("those accounts can't create residents");
  expect(screen.getByTestId('billing-status')).toHaveTextContent('Stripe is in test mode.');
  const toggle = screen.getByLabelText('New accounts pay for their residents');
  await fireEvent.click(toggle);
  await fireEvent.submit(toggle.closest('form'));
  const [, body] = router.patch.mock.calls.at(-1);
  expect(body.get('setting[billing_enabled]')).toBe('true');
});

test('the free trial is offered by default and can be switched off', async () => {
  render(Settings, {
    setting: { site_name: 'Test House', max_accounts: 30, billing_enabled: true, free_trial_enabled: true },
    billing: { accounts_required: 2, payment_open: true, configured: true, test_mode: true },
  });
  const toggle = screen.getByLabelText('Offer the free trial');
  expect(toggle).toHaveAttribute('aria-checked', 'true');
  await fireEvent.click(toggle);
  await fireEvent.submit(toggle.closest('form'));
  const [, body] = router.patch.mock.calls.at(-1);
  expect(body.get('setting[free_trial_enabled]')).toBe('false');
  expect(body.get('setting[billing_enabled]')).toBe('true');
});

test('turns on scanned-page transcription with a daily ceiling, and says what is sent', async () => {
  render(Settings, {
    setting: {
      site_name: 'Test House',
      max_accounts: 30,
      field_ocr_enabled: false,
      field_ocr_daily_usd_ceiling: '1.0',
    },
    field_ocr: { enabled: false, enabled_at: null, ceiling_usd: '1.0', spent_today: '0.0' },
  });
  expect(screen.getByText(/Only PDFs brought in after it is turned on are sent/)).toBeVisible();
  expect(screen.getByTestId('field-ocr-status')).toHaveTextContent('Spent today: $0.0000.');
  await fireEvent.click(screen.getByLabelText('Transcribe scanned PDF pages'));
  const ceiling = screen.getByLabelText('Most the house spends on it per day (USD)');
  await fireEvent.input(ceiling, { target: { value: '2.5' } });
  await fireEvent.submit(ceiling.closest('form'));
  const [, body] = router.patch.mock.calls.at(-1);
  expect(body.get('setting[field_ocr_enabled]')).toBe('true');
  expect(body.get('setting[field_ocr_daily_usd_ceiling]')).toBe('2.5');
});

test('sets the reflexes scope to one of three states, with no resident picker', async () => {
  render(Settings, {
    setting: { site_name: 'Test House', max_accounts: 30, follow_through_scope: 'off', reflexes_scope: 'disabled' },
    follow_through_residents: [{ id: 'BJZbJx', name: 'Lume', account: 'Daniel', follow_through: true }],
  });
  const reflexScope = screen.getByRole('radiogroup', { name: 'Reflexes scope' });
  expect(
    within(reflexScope)
      .getAllByRole('radio')
      .map((r) => r.textContent.trim())
  ).toEqual(['Disabled', "Account's choice", 'Enabled']);
  expect(screen.getByTestId('reflexes-scope-explain')).toHaveTextContent('whatever an account has chosen');

  await fireEvent.click(within(reflexScope).getByRole('radio', { name: "Account's choice" }));
  expect(screen.getByTestId('reflexes-scope-explain')).toHaveTextContent("Each account's own Reflexes switch decides");
  expect(screen.queryByLabelText('Reflexes for Lume')).toBeNull();
  await fireEvent.submit(reflexScope.closest('form'));
  const [, body] = router.patch.mock.calls.at(-1);
  expect(body.get('setting[reflexes_scope]')).toBe('account_choice');
  expect(body.get('setting[follow_through_scope]')).toBe('off');
  expect(body.has('setting[reflexes_resident_ids][]')).toBe(false);
  expect(body.getAll('setting[follow_through_resident_ids][]')).toEqual(['', 'BJZbJx']);

  await fireEvent.click(within(reflexScope).getByRole('radio', { name: 'Enabled' }));
  expect(within(reflexScope).getByRole('radio', { name: 'Enabled' })).toHaveAttribute('aria-checked', 'true');
  expect(screen.getByTestId('reflexes-scope-explain')).toHaveTextContent("Every resident's posts are checked");
});

test('picks the residents whose backups are never removed', async () => {
  render(Settings, {
    setting: { site_name: 'Test House', max_accounts: 30, follow_through_scope: 'off' },
    backup_never_removed_residents: [
      { id: 'BJZbJx', name: 'Wing', account: 'Nexus', backup_never_removed: false },
      { id: 'AYawJx', name: 'Dora', account: 'Other', backup_never_removed: true },
    ],
  });
  expect(screen.getByText('Residents whose backups are never removed')).toBeVisible();
  expect(screen.getByText(/the house removes none of its backups, however much space they take/)).toBeVisible();

  await fireEvent.click(screen.getByLabelText('Never remove backups of Wing'));
  await fireEvent.click(screen.getByLabelText('Never remove backups of Dora'));

  await fireEvent.submit(screen.getByLabelText('Find a resident whose backups are never removed').closest('form'));
  const [, body] = router.patch.mock.calls.at(-1);
  expect(body.getAll('setting[backup_never_removed_resident_ids][]')).toEqual(['', 'BJZbJx']);
});

test('switches residents on for site announcements and says the switch grants nothing else', async () => {
  render(Settings, {
    setting: { site_name: 'Test House', max_accounts: 30, follow_through_scope: 'off' },
    site_announcement_residents: [
      { id: 'BJZbJx', name: 'Lume', account: 'Daniel', can_post_site_announcements: false },
      { id: 'AYawJx', name: 'Mira', account: 'Daniel', can_post_site_announcements: true },
    ],
  });
  expect(screen.getByText('Residents who can post site announcements')).toBeVisible();
  expect(screen.getByText(/it is not site admin, and it opens no account/)).toBeVisible();
  expect(screen.getByText('1 of 2 switched on')).toBeVisible();

  await fireEvent.click(screen.getByLabelText('Site announcements for Lume'));
  await fireEvent.click(screen.getByLabelText('Site announcements for Mira'));
  expect(screen.getByText('1 of 2 switched on')).toBeVisible();

  await fireEvent.submit(screen.getByLabelText('Find a resident for site announcements').closest('form'));
  const [, body] = router.patch.mock.calls.at(-1);
  expect(body.getAll('setting[site_announcement_resident_ids][]')).toEqual(['', 'BJZbJx']);
});
