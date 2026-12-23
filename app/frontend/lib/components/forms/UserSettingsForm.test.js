import { fireEvent, render, screen } from '@testing-library/svelte';
import { router } from '@inertiajs/svelte';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import UserSettingsForm from './UserSettingsForm.svelte';

const user = { id: 'a', email_address: 'dana@example.com', first_name: 'Dana', last_name: 'Reyes', chat_colour: null };
const timezones = [{ value: 'Madrid', label: '(GMT+01:00) Madrid' }];

async function save(timezone) {
  render(UserSettingsForm, { user: { ...user, timezone }, timezones });
  await fireEvent.click(screen.getByRole('button', { name: 'Save Changes' }));
  return router.patch.mock.calls[0][1].user;
}

describe('UserSettingsForm timezone', () => {
  beforeEach(() => {
    router.patch = vi.fn();
  });

  it('leaves out a timezone nobody chose, so saving cannot blank one filled in meanwhile', async () => {
    const sent = await save(null);
    expect(sent.first_name).toBe('Dana');
    expect(sent).not.toHaveProperty('timezone');
  });

  it('sends a chosen timezone', async () => {
    expect((await save('Madrid')).timezone).toBe('Madrid');
  });
});
