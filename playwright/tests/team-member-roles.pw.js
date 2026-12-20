import { test, expect } from '@playwright/experimental-ct-svelte';
import TeamMembersCard from '../../app/frontend/lib/components/accounts/TeamMembersCard.svelte';

// The role control on the Users page: a select only where the server offers
// more than one role (Membership#role_options_for), a badge otherwise.

function member(id, role, roleOptions, name = `Person ${id}`) {
  return {
    id,
    user_id: id,
    role,
    role_options: roleOptions,
    display_name: name,
    confirmed_at: '2026-12-01T10:00:00Z',
    can_remove: true,
    user: { id, email_address: `p${id}@example.com`, full_name: name },
  };
}

test('offers the roles the server allows and reports the pick', async ({ mount, page }) => {
  const changes = [];
  await mount(TeamMembersCard, {
    props: {
      members: [
        member('a', 'owner', [], 'Owner Person'),
        member('b', 'member', ['admin', 'member'], 'Ioan'),
      ],
      canManage: true,
      currentUserId: 'z',
      formatDate: (value) => value,
      onInvite: () => {},
      onRemoveMember: () => {},
      onChangeRole: (m, role) => changes.push([m.id, role]),
    },
  });

  const selects = page.getByTestId('member-role-select');
  await expect(selects).toHaveCount(1);
  const select = page.getByLabel('Role for Ioan');
  await expect(select).toHaveValue('member');
  await expect(select.locator('option')).toHaveText(['admin', 'member']);

  await select.selectOption('admin');
  await expect.poll(() => changes).toEqual([['b', 'admin']]);
  // Until the server's answer refreshes the props, the control shows the saved role.
  await expect(select).toHaveValue('member');
  await expect(page.getByText('owner', { exact: true })).toBeVisible();
});
