import { expect, test } from 'vitest';
import { agentSettingsPayload } from './settings-payload.js';

const base = { name: 'Lume', account_admin: true, allowance_brake_threshold_percent: 10, scheduled_wakes_essential: false };
const owner = { canManageAccountAdmin: true, canManageAllowanceBrake: true };

test('an unrelated save from a tab that loaded with admin on leaves a revoke made elsewhere alone', () => {
  const sent = agentSettingsPayload({ ...base, name: 'Lume 2' }, { ...owner, loadedAccountAdmin: true });
  expect(sent).not.toHaveProperty('account_admin');
  expect(sent.name).toBe('Lume 2');
});

test('the switch is sent when the owner moved it', () => {
  expect(agentSettingsPayload({ ...base, account_admin: false }, { ...owner, loadedAccountAdmin: true }).account_admin).toBe(false);
  expect(agentSettingsPayload({ ...base, account_admin: true }, { ...owner, loadedAccountAdmin: false }).account_admin).toBe(true);
});

test('someone who cannot manage it never sends it', () => {
  const sent = agentSettingsPayload({ ...base, account_admin: false }, { loadedAccountAdmin: true, canManageAccountAdmin: false, canManageAllowanceBrake: false });
  expect(sent).not.toHaveProperty('account_admin');
  expect(sent).not.toHaveProperty('allowance_brake_threshold_percent');
  expect(sent).not.toHaveProperty('scheduled_wakes_essential');
});
